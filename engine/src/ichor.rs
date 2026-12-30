//! Headless ICHOR. Only the attached renderer may send replies to the PTY.
use nekyia_session::worker_frame::{FrameRequest, MAX_EVENTS, MAX_FRAME};
use serde_json::{Value, json};
use std::{io, marker::PhantomData, num::NonZeroU16, rc::Rc};

#[path = "ichor_checkpoint.rs"]
mod checkpoint;

const HISTORY: u32 = 1200;

#[repr(C)]
#[derive(Default)]
struct View {
    cols: u32,
    rows: u32,
    cursor_x: u32,
    cursor_y: u32,
    cursor_visible: u32,
    alternate: u32,
    history_rows: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default, PartialEq, Eq, Debug)]
struct Cell {
    scalar: u32,
    mark: u32,
    fg: u32,
    bg: u32,
    flags: u32,
}

#[repr(C)]
#[derive(Default)]
struct Status {
    archived: u64,
    generation: u64,
    history_rows: u32,
    bracketed_paste: u32,
    application_cursor: u32,
    alternate: u32,
}

// Layouts and slice lengths (in elements) follow the generated ichor.h.
const _: () = {
    assert!(size_of::<View>() == 28);
    assert!(size_of::<Cell>() == 20);
    assert!(size_of::<Status>() == 32);
};

#[link(name = "ichor", kind = "static")]
unsafe extern "C" {
    fn blood_thread_enter() -> i32;
    fn blood_thread_leave();
    fn ichor_create(cols: u32, rows: u32, history: u32) -> u64;
    fn ichor_destroy(handle: u64) -> u32;
    fn ichor_feed(handle: u64, bytes: *const u8, len: usize) -> u64;
    fn ichor_finish(handle: u64) -> u64;
    fn ichor_resize(handle: u64, cols: u32, rows: u32) -> u64;
    fn ichor_changes(handle: u64, since: u64, view: *mut View, dirty: *mut u8, rows: usize) -> u64;
    fn ichor_status(handle: u64, status: *mut Status) -> u64;
    fn ichor_input_modes(handle: u64) -> u32;
    fn ichor_command_mark(handle: u64) -> u32;
    fn ichor_command_events(handle: u64, after: u64, out: *mut u32, len: usize) -> u64;
    fn ichor_active_view(handle: u64, view: *mut View) -> u64;
    fn ichor_primary_view(handle: u64, view: *mut View) -> u64;
    fn ichor_read_row(handle: u64, row: u32, cells: *mut Cell, len: usize) -> u64;
    fn ichor_read_primary_row(handle: u64, row: u32, cells: *mut Cell, len: usize) -> u64;
    fn ichor_cluster(handle: u64, row: u32, x: u32, scalars: *mut u32, len: usize) -> u64;
    fn ichor_primary_cluster(handle: u64, row: u32, x: u32, scalars: *mut u32, len: usize) -> u64;
}

// Handles are thread-affine. The last handle leaves Blood only after destroy.
thread_local! {
    static USERS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

struct Runtime(PhantomData<Rc<()>>);

impl Runtime {
    fn enter() -> io::Result<Self> {
        USERS.with(|users| {
            if users.get() == 0 && unsafe { blood_thread_enter() } != 0 {
                return Err(io::Error::other("ICHOR runtime unavailable"));
            }
            users.set(users.get() + 1);
            Ok(Self(PhantomData))
        })
    }
}

impl Drop for Runtime {
    fn drop(&mut self) {
        USERS.with(|users| {
            users.set(users.get() - 1);
            if users.get() == 0 {
                unsafe { blood_thread_leave() };
            }
        });
    }
}

pub(super) struct Terminal {
    _runtime: Runtime,
    handle: u64,
    cols: u32,
    rows: u32,
    failed: bool,
    // Allocate the native output buffers only when an agent actually reads.
    cells: Vec<Cell>,
    dirty: Vec<u8>,
}

impl Drop for Terminal {
    fn drop(&mut self) {
        unsafe {
            ichor_finish(self.handle);
            ichor_destroy(self.handle);
        }
    }
}

impl Terminal {
    pub(super) fn new(rows: NonZeroU16, cols: NonZeroU16) -> io::Result<Self> {
        let runtime = Runtime::enter()?;
        let (cols, rows) = (u32::from(cols.get()), u32::from(rows.get()));
        let handle = unsafe { ichor_create(cols, rows, HISTORY) };
        if handle == 0 {
            return Err(io::Error::other("ICHOR rejected terminal creation"));
        }
        Ok(Self {
            _runtime: runtime,
            handle,
            cols,
            rows,
            failed: false,
            cells: Vec::new(),
            dirty: Vec::new(),
        })
    }

    pub(super) fn process(&mut self, bytes: &[u8]) {
        if !self.failed && !bytes.is_empty() {
            // Preserve partial UTF-8/escape sequences across reads. Never replay
            // ICHOR's bounded device replies into the holder's input queue.
            self.failed = unsafe { ichor_feed(self.handle, bytes.as_ptr(), bytes.len()) } == 0;
        }
    }

    pub(super) fn set_size(&mut self, rows: NonZeroU16, cols: NonZeroU16) -> io::Result<()> {
        let (cols, rows) = (u32::from(cols.get()), u32::from(rows.get()));
        if self.failed || unsafe { ichor_resize(self.handle, cols, rows) } == 0 {
            self.failed = true;
            return Err(io::Error::other("ICHOR resize failed"));
        }
        self.cols = cols;
        self.rows = rows;
        Ok(())
    }

    fn valid(&self, view: &View) -> bool {
        (view.cols, view.rows) == (self.cols, self.rows)
            && view.history_rows <= HISTORY
            && view.cursor_x < view.cols
            && view.cursor_y < view.rows
    }

    // Never build a screen or parse escape sequences a second time for a watch.
    pub(super) fn command_ready(&self, after: u64) -> bool {
        let mut marks = [0; MAX_EVENTS];
        let latest =
            unsafe { ichor_command_events(self.handle, after, marks.as_mut_ptr(), marks.len()) };
        let Some(count) = latest
            .checked_sub(after)
            .filter(|n| *n <= MAX_EVENTS as u64)
        else {
            return true; // Reset or overwritten events.
        };
        self.failed
            || marks[..count as usize]
                .iter()
                .any(|&mark| phase(mark) == Some("finished"))
    }

    fn command_events(&self, after: u64, frame: &mut Value) -> Option<()> {
        // No drains or reader state. This handle stays on the holder thread
        // and cannot be fed or resized between the snapshot and these calls.
        let mut marks = [0; MAX_EVENTS];
        let latest =
            unsafe { ichor_command_events(self.handle, after, marks.as_mut_ptr(), marks.len()) };
        // ICHOR returns the latest retained window for a future cursor.
        let reset = after > latest;
        let available = if reset { latest } else { latest - after };
        let count = available.min(MAX_EVENTS as u64);
        let mut events = Vec::with_capacity(count as usize);
        for (i, &mark) in marks[..count as usize].iter().enumerate() {
            let seq = latest - count + i as u64 + 1;
            let mut event = json!({"seq":seq, "command":phase(mark)?});
            // A prompt or edit can carry the previous command's status.
            // Report it in the event stream only on the corresponding D.
            if mark & 255 == 4
                && let Some(code) = exit_code(mark)
            {
                event["exit_code"] = json!(code);
            }
            events.push(event);
        }
        frame["events"] = Value::Array(events);
        frame["event_seq"] = json!(latest);
        frame["events_lost"] = json!(available - count);
        frame["events_reset"] = json!(reset);
        Some(())
    }

    pub(super) fn agent_frame(&mut self, request: impl Into<FrameRequest>) -> Value {
        if self.failed {
            return json!({"error": "ichor_unavailable"});
        }
        let FrameRequest {
            since,
            region,
            events_since,
        } = request.into();
        let mut view = View::default();
        let cols = self.cols as usize;
        // One reusable row and a change mask per holder. Do not materialize
        // the whole screen, even on an incremental read after a full scroll.
        self.cells.resize(cols, Cell::default());
        self.dirty.resize(self.rows as usize, 0);
        let revision = unsafe {
            ichor_changes(
                self.handle,
                since,
                &mut view,
                self.dirty.as_mut_ptr(),
                self.dirty.len(),
            )
        };
        if revision == 0 || !self.valid(&view) {
            return json!({"error": "ichor_snapshot_failed"});
        }
        // The C API signals invalidation (scroll, reset, resize, buffer switch
        // or future revision) by marking every row. A complete replacement is
        // also valid when ordinary edits happened to dirty the entire screen.
        let base = if self.dirty.contains(&0) { since } else { 0 };
        let mut frame = json!({
            "revision": revision, "base": base, "cols": view.cols, "rows": view.rows,
            "cursor_x": view.cursor_x, "cursor_y": view.cursor_y,
            "alternate": view.alternate != 0, "lines": [],
        });
        // The PTY can emit shell integration hints. Keep them separate
        // from the guard's worker status and the child process exit.
        let mark = unsafe { ichor_command_mark(self.handle) };
        if let Some(phase) = phase(mark) {
            frame["command"] = json!(phase);
            if let Some(code) = exit_code(mark) {
                frame["exit_code"] = json!(code);
            }
        }
        if let Some(after) = events_since
            && self.command_events(after, &mut frame).is_none()
        {
            return json!({"error": "ichor_events_failed"});
        }
        let rows = view.rows as usize;
        let bounds = if let Some(region) = region {
            frame["region"] = region.clipped(rows);
            region.bounds(rows)
        } else {
            0..rows
        };
        let mut size = frame.to_string().len();
        let lines = frame["lines"].as_array_mut().unwrap();
        for y in bounds {
            if self.dirty[y] == 0 {
                continue;
            }
            let ordinal = view.history_rows + y as u32;
            let rev =
                unsafe { ichor_read_row(self.handle, ordinal, self.cells.as_mut_ptr(), cols) };
            if rev != revision {
                return json!({"error": "ichor_snapshot_failed"});
            }
            let Some(text) = self.agent_line(&self.cells, ordinal) else {
                return json!({"error": "ichor_cluster_failed"});
            };
            let line = json!({"y": y, "text": text});
            // Count the actual JSON escaping and separators. A partial frame
            // must never advance a reader's revision past missing changes.
            size += line.to_string().len() + usize::from(!lines.is_empty());
            if size > MAX_FRAME {
                return json!({"error": "frame_too_large"});
            }
            lines.push(line);
        }
        frame
    }

    fn agent_line(&self, row: &[Cell], ordinal: u32) -> Option<String> {
        let mut text = String::new();
        for (x, &cell) in row.iter().enumerate() {
            if cell.scalar == 0 {
                continue;
            }
            if cell.hidden() {
                text.push(' ');
                if row.get(x + 1).is_some_and(|next| next.scalar == 0) {
                    text.push(' ');
                }
            } else {
                self.push_glyph(&mut text, cell, ordinal, x as u32, false)?;
            }
        }
        // Omit invisible Unicode tags and directional controls from the agent
        // view. Preserve joiners, variation selectors and combining marks.
        if !text.is_ascii() {
            text.retain(|ch| {
                !matches!(ch,
                    '\u{061c}' | '\u{200b}' | '\u{200e}' | '\u{200f}' |
                    '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' |
                    '\u{feff}' | '\u{e0000}'..='\u{e007f}'
                )
            });
        }
        text.truncate(text.trim_end_matches(' ').len());
        Some(text)
    }

    fn push_glyph(
        &self,
        out: &mut String,
        cell: Cell,
        ordinal: u32,
        x: u32,
        primary: bool,
    ) -> Option<()> {
        let mut scalars = [0u32; 16];
        let count = if cell.mark == 0 {
            scalars[0] = cell.scalar;
            1
        } else {
            let cluster = if primary {
                ichor_primary_cluster
            } else {
                ichor_cluster
            };
            unsafe {
                cluster(self.handle, ordinal, x, scalars.as_mut_ptr(), scalars.len()) as usize
            }
        };
        if count == 0 {
            return None;
        }
        for &cp in scalars.get(..count)? {
            let ch = char::from_u32(cp)
                .filter(|ch| !ch.is_control())
                .unwrap_or(char::REPLACEMENT_CHARACTER);
            out.push(ch);
        }
        Some(())
    }
}

fn phase(mark: u32) -> Option<&'static str> {
    match mark & 255 {
        1 => Some("prompt"),
        2 => Some("editing"),
        3 => Some("running"),
        4 => Some("finished"),
        _ => None,
    }
}

fn exit_code(mark: u32) -> Option<u32> {
    (mark >> 8).checked_sub(1).filter(|&n| n <= 255)
}

impl Cell {
    fn hidden(self) -> bool {
        // The two default colors have different meanings despite both being 0.
        self.flags & 64 != 0 || (self.fg != 0 && self.fg == self.bg)
    }
}

#[cfg(test)]
#[path = "ichor_tests.rs"]
mod tests;
