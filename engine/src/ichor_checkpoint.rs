//! Rebuild only resolved cells and whitelisted terminal modes. Never send
//! captured PTY output, device queries, titles, hyperlinks or clipboard data.
use super::{
    Cell, Status, Terminal, View, ichor_active_view, ichor_input_modes, ichor_primary_view,
    ichor_read_primary_row, ichor_read_row, ichor_status,
};
use std::fmt::Write;

// Leave room for the H and D headers in the attach queue.
pub(super) const LIMIT: usize = crate::MAX_OUTPUT - 10;
const RESET: &str = "\x18\x1b\\\x1bc\x1b[3J";
const ALTERNATE: &str = "\x1b[?1049h\x1b[0m\x1b[?6l\x1b[r";

#[repr(C)]
#[derive(Default)]
struct Resume {
    fg: u32,
    bg: u32,
    flags: u32,
    top: u32,
    bottom: u32,
    origin: u32,
    pending: u32,
    autowrap: u32,
    insert: u32,
    keyboard: u32,
}

const _: () = assert!(size_of::<Resume>() == 40);

unsafe extern "C" {
    fn ichor_wrap_columns(handle: u64, ordinal: u32, primary: u32) -> u32;
    fn ichor_resume_columns(handle: u64, ordinal: u32, primary: u32) -> u32;
    fn ichor_resume_state(handle: u64, primary: u32, state: *mut Resume) -> u64;
}

struct Screen {
    view: View,
    primary: bool,
    footer: String,
    stop: u32,
    start: u32,
    visible_cost: usize,
}

impl Terminal {
    pub(crate) fn checkpoint(&self) -> Vec<u8> {
        // Prefer full history, then the newest contiguous tail that fits. Never
        // deliver a partial row or an unterminated escape.
        self.render(LIMIT)
            .unwrap_or_else(|| RESET.to_owned())
            .into_bytes()
    }

    pub(super) fn render(&self, limit: usize) -> Option<String> {
        if self.failed {
            return None;
        }
        let mut view = View::default();
        let mut status = Status::default();
        let rev = unsafe { ichor_active_view(self.handle, &mut view) };
        if rev == 0 || unsafe { ichor_status(self.handle, &mut status) } != rev {
            return None;
        }
        let modes = unsafe { ichor_input_modes(self.handle) };
        let alternate = view.alternate != 0;
        let mut screens = Vec::with_capacity(2);
        let mut cells = Vec::new();
        if alternate {
            let mut primary = View::default();
            if unsafe { ichor_primary_view(self.handle, &mut primary) } != rev {
                return None;
            }
            screens.push(self.prepare_screen(primary, true, rev, &mut cells)?);
        }
        screens.push(self.prepare_screen(view, false, rev, &mut cells)?);
        let mut tail = String::new();
        if status.application_cursor != 0 {
            tail.push_str("\x1b[?1h");
        }
        if status.bracketed_paste != 0 {
            tail.push_str("\x1b[?2004h");
        }
        for (bit, mode) in [1000, 1002, 1003, 1006, 1004].into_iter().enumerate() {
            if modes & (1 << bit) != 0 {
                write!(tail, "\x1b[?{mode}h").unwrap();
            }
        }
        // Most checkpoints fit. Serialize once and only price individual
        // rows if the complete replay would overflow the attach queue.
        let mut out = String::new();
        let mut compose = |screens: &[Screen], cells: &mut [Cell]| -> Option<()> {
            out.clear();
            out.push_str(RESET);
            for (i, screen) in screens.iter().enumerate() {
                if i == 1 {
                    out.push_str(ALTERNATE);
                }
                self.append_rows(&mut out, screen, rev, limit, cells)?;
                out.push_str(&screen.footer);
            }
            out.push_str(&tail);
            (out.len() <= limit).then_some(())
        };
        if compose(&screens, &mut cells).is_some() {
            return Some(out);
        }
        let fixed = RESET.len() + tail.len() + usize::from(alternate) * ALTERNATE.len();
        let mut remaining = limit.checked_sub(fixed)?;
        let mut scratch = String::new();
        for screen in &mut screens {
            screen.visible_cost = self.visible_cost(screen, rev, &mut cells, &mut scratch)?;
            remaining = remaining.checked_sub(screen.footer.len() + screen.visible_cost)?;
        }
        for screen in &mut screens {
            if screen.view.history_rows == 0 {
                continue;
            }
            let (start, cost) =
                self.tail_start(screen, rev, &mut cells, &mut scratch, remaining)?;
            remaining -= cost.saturating_sub(screen.visible_cost);
            screen.start = start;
        }
        compose(&screens, &mut cells)?;
        Some(out)
    }

    fn prepare_screen(
        &self,
        view: View,
        primary: bool,
        rev: u64,
        cells: &mut Vec<Cell>,
    ) -> Option<Screen> {
        let mut state = Resume::default();
        if !self.valid(&view)
            || unsafe { ichor_resume_state(self.handle, primary.into(), &mut state) } != rev
            || state.top > state.bottom
            || state.bottom >= view.rows
        {
            return None;
        }
        cells.resize(view.cols as usize, Cell::default());
        let mut footer = String::new();
        self.append_footer(&mut footer, &view, &state, rev, primary, cells)?;
        let stop = self.stop(&view, primary);
        Some(Screen {
            view,
            primary,
            footer,
            stop,
            start: 0,
            visible_cost: 0,
        })
    }

    fn stop(&self, view: &View, primary: bool) -> u32 {
        let history = view.history_rows;
        let mut stop = history + view.rows;
        while stop > history
            && unsafe { ichor_resume_columns(self.handle, stop - 1, primary.into()) } == 0
        {
            stop -= 1;
        }
        stop
    }

    fn written(&self, ordinal: u32, primary: bool, wrap: u32) -> u32 {
        let extent = if wrap != 0 {
            wrap
        } else {
            unsafe { ichor_resume_columns(self.handle, ordinal, primary.into()) }
        };
        extent.saturating_sub(1)
    }

    fn visible_cost(
        &self,
        screen: &Screen,
        rev: u64,
        cells: &mut [Cell],
        scratch: &mut String,
    ) -> Option<usize> {
        let view = &screen.view;
        let start = view.history_rows;
        let mut continued = None;
        let mut cost = 0usize;
        for ordinal in start..screen.stop {
            self.row(ordinal, rev, screen.primary, cells)?;
            if ordinal != start {
                cost = cost.checked_add(prefix_len(cells, continued))?;
            }
            let wrap = unsafe { ichor_wrap_columns(self.handle, ordinal, screen.primary.into()) };
            let written = self.written(ordinal, screen.primary, wrap);
            let end = row_end(cells, wrap, written, continued.is_some())?;
            continued = (wrap != 0).then_some(end);
            let body = self.measure_body(scratch, view, cells, end, ordinal, screen.primary)?;
            cost = cost.checked_add(body)?;
        }
        Some(cost)
    }

    // Walk rows backwards once so the newest contiguous tail is selected with
    // exact byte costs. Each row has two possible layouts: following a hard
    // boundary or continuing a soft wrap.
    fn tail_start(
        &self,
        screen: &Screen,
        rev: u64,
        cells: &mut [Cell],
        scratch: &mut String,
        extra: usize,
    ) -> Option<(u32, usize)> {
        let view = &screen.view;
        let history = view.history_rows as usize;
        let rows = view.rows as usize;
        let base_shift = history + rows - screen.stop as usize;
        let limit = screen.visible_cost.checked_add(extra)?;
        let mut best = None;
        let mut next: Option<([usize; 2], usize)> = None;
        for ordinal in (0..screen.stop).rev() {
            self.row(ordinal, rev, screen.primary, cells)?;
            let needed = cells.len() - usize::from(cells.get(1).is_some_and(|c| c.scalar == 0));
            let wrap = unsafe { ichor_wrap_columns(self.handle, ordinal, screen.primary.into()) };
            let written = self.written(ordinal, screen.primary, wrap);
            let end0 = row_end(cells, wrap, written, false)?;
            let end1 = row_end(cells, wrap, written, true)?;
            let body0 = self.measure_body(scratch, view, cells, end0, ordinal, screen.primary)?;
            let body1 = if end1 == end0 {
                body0
            } else {
                self.measure_body(scratch, view, cells, end1, ordinal, screen.primary)?
            };
            let mut costs = [0usize; 2];
            for (state, (body, end)) in [(body0, end0), (body1, end1)].into_iter().enumerate() {
                let continued = (wrap != 0).then_some(end);
                costs[state] = if let Some((suffix, next_needed)) = next {
                    let gap = match continued {
                        None => 2,
                        Some(used) => next_needed.saturating_sub(used),
                    };
                    let next_state = usize::from(continued.is_some());
                    body.checked_add(gap)?.checked_add(suffix[next_state])?
                } else {
                    body
                };
            }
            if ordinal as usize <= history {
                let shift = base_shift.min(history - ordinal as usize);
                if let Some(total) = costs[0].checked_add(shift_len(shift))
                    && total <= limit
                {
                    best = Some((ordinal, total));
                }
            }
            // A longer suffix must include one of these two encodings.
            if costs[0].min(costs[1]) > limit {
                break;
            }
            next = Some((costs, needed));
        }
        best
    }

    fn measure_body(
        &self,
        scratch: &mut String,
        view: &View,
        cells: &[Cell],
        end: usize,
        ordinal: u32,
        primary: bool,
    ) -> Option<usize> {
        scratch.clear();
        self.append_row_body(scratch, view, cells, end, ordinal, primary)?;
        Some(scratch.len())
    }

    fn append_footer(
        &self,
        out: &mut String,
        view: &View,
        state: &Resume,
        rev: u64,
        primary: bool,
        cells: &mut [Cell],
    ) -> Option<()> {
        // Set margins only after painting the grid. CUP is relative to the
        // top margin in origin mode, while IchorView always uses physical y.
        if state.top != 0 || state.bottom + 1 != view.rows {
            write!(out, "\x1b[{};{}r", state.top + 1, state.bottom + 1).unwrap();
        }
        let mut y = view.cursor_y;
        if state.origin != 0 {
            out.push_str("\x1b[?6h");
            y = y.checked_sub(state.top)?;
        }
        if !primary && state.autowrap == 0 {
            out.push_str("\x1b[?7l");
        }
        if state.pending != 0 && view.cursor_x + 1 == view.cols {
            // CUP alone clears the delayed wrap. Repaint the margin glyph
            // (including its leading cell for a wide cluster) to arm it.
            let ordinal = view.history_rows + view.cursor_y;
            self.row(ordinal, rev, primary, cells)?;
            let x = cells.iter().rposition(|c| c.scalar != 0)?;
            write!(out, "\x1b[{};{}H", y + 1, x + 1).unwrap();
            cells[x].append_style(out);
            self.push_glyph(out, cells[x], ordinal, x as u32, primary)?;
        } else {
            write!(out, "\x1b[{};{}H", y + 1, view.cursor_x + 1).unwrap();
        }
        Cell {
            fg: state.fg,
            bg: state.bg,
            flags: state.flags,
            ..Cell::default()
        }
        .append_style(out);
        if !primary && state.insert != 0 {
            out.push_str("\x1b[4h");
        }
        if state.keyboard != 0 {
            write!(out, "\x1b[={}u", state.keyboard & 31).unwrap();
        }
        out.push_str(if view.cursor_visible != 0 {
            "\x1b[?25h"
        } else {
            "\x1b[?25l"
        });
        Some(())
    }

    fn append_rows(
        &self,
        out: &mut String,
        screen: &Screen,
        rev: u64,
        limit: usize,
        cells: &mut [Cell],
    ) -> Option<()> {
        let view = &screen.view;
        let start = screen.start;
        let mut continued = None;
        for ordinal in start..screen.stop {
            self.row(ordinal, rev, screen.primary, cells)?;
            if let Some(used) = continued {
                // A wide first glyph wraps naturally one column before the
                // margin. An edited or physically widened row can be shorter
                // still. Pad only enough to trigger the same delayed wrap.
                let wide = cells.get(1).is_some_and(|c| c.scalar == 0);
                let needed = cells.len() - usize::from(wide);
                if used < needed {
                    out.extend(std::iter::repeat_n(' ', needed - used));
                }
            } else if ordinal != start {
                out.push_str("\r\n");
            }
            let wrap = unsafe { ichor_wrap_columns(self.handle, ordinal, screen.primary.into()) };
            let written = self.written(ordinal, screen.primary, wrap);
            let end = row_end(cells, wrap, written, continued.is_some())?;
            continued = (wrap != 0).then_some(end);
            self.append_row_body(out, view, cells, end, ordinal, screen.primary)?;
            if out.len() > limit {
                return None;
            }
        }
        // Archive the last history rows without writing into fresh rows.
        let shift = (view.history_rows as usize + view.rows as usize - screen.stop as usize)
            .min(view.history_rows as usize - start as usize);
        if shift != 0 {
            write!(out, "\x1b[{shift}S").unwrap();
        }
        Some(())
    }

    fn append_row_body(
        &self,
        out: &mut String,
        view: &View,
        cells: &[Cell],
        end: usize,
        ordinal: u32,
        primary: bool,
    ) -> Option<()> {
        let mut style = (0, 0, 0);
        for (x, &cell) in cells.get(..end)?.iter().enumerate() {
            if cell.scalar == 0 {
                continue;
            }
            if style != cell.style() {
                cell.append_style(out);
                style = cell.style();
            }
            self.push_glyph(out, cell, ordinal, x as u32, primary)?;
        }
        if style != (0, 0, 0) {
            out.push_str("\x1b[0m");
        }
        // Paint an erased suffix without converting it into written spaces. A
        // soft scroll may itself have inherited a background.
        if let Some(blank) = cells.get(end) {
            if blank.bg != 0 {
                blank.append_style(out);
                out.push_str("\x1b[K\x1b[0m");
            } else if ordinal >= view.rows && cells[0].bg != 0 {
                out.push_str("\x1b[K");
            }
        }
        Some(())
    }

    fn row(&self, ordinal: u32, rev: u64, primary: bool, cells: &mut [Cell]) -> Option<()> {
        let read = if primary {
            ichor_read_primary_row
        } else {
            ichor_read_row
        };
        let result = unsafe { read(self.handle, ordinal, cells.as_mut_ptr(), cells.len()) };
        (result == rev).then_some(())
    }
}

fn row_end(cells: &[Cell], wrap: u32, written: u32, continued: bool) -> Option<usize> {
    let mut end = (written as usize).max(usize::from(continued));
    // A wider grid can expose default cells beyond the old erased suffix. EL
    // would incorrectly color the newly added columns.
    if wrap == 0
        && let Some(blank) = cells.get(end)
        && blank.bg != 0
        && cells.last()?.bg == 0
    {
        end += cells[end..].iter().take_while(|c| c.bg == blank.bg).count();
    }
    Some(end)
}

fn prefix_len(cells: &[Cell], continued: Option<usize>) -> usize {
    let Some(used) = continued else {
        return 2;
    };
    let wide = cells.get(1).is_some_and(|c| c.scalar == 0);
    let needed = cells.len() - usize::from(wide);
    needed.saturating_sub(used)
}

fn shift_len(shift: usize) -> usize {
    if shift == 0 {
        return 0;
    }
    let mut digits = 0;
    let mut value = shift;
    while value != 0 {
        digits += 1;
        value /= 10;
    }
    3 + digits
}

impl Cell {
    fn style(self) -> (u32, u32, u32) {
        (self.flags, self.fg, self.bg)
    }

    fn append_style(self, out: &mut String) {
        out.push_str("\x1b[0");
        for (bit, code) in [1, 2, 3, 4, 5, 7, 8, 9].into_iter().enumerate() {
            if self.flags & (1 << bit) != 0 {
                write!(out, ";{code}").unwrap();
            }
        }
        for (channel, value) in [(38, self.fg), (48, self.bg)] {
            let [kind, r, g, b] = value.to_be_bytes();
            match kind {
                1 => write!(out, ";{channel};5;{b}").unwrap(),
                2 => write!(out, ";{channel};2;{r};{g};{b}").unwrap(),
                _ => {}
            }
        }
        out.push('m');
    }
}
