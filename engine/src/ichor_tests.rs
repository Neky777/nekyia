use super::*;

fn terminal(rows: u16, cols: u16) -> Terminal {
    Terminal::new(rows.try_into().unwrap(), cols.try_into().unwrap()).unwrap()
}

#[test]
fn independent_readers_get_only_changed_visible_rows() {
    let mut term = terminal(4, 40);
    term.process(b"one\r\ntwo");
    let initial = term.agent_frame(0);
    let first = initial["revision"].as_u64().unwrap();
    assert_eq!(initial["lines"].as_array().unwrap().len(), 4);
    assert_eq!(initial["base"], 0);
    term.process(b"\r\x1b[2K");
    let delta = term.agent_frame(first);
    assert_eq!(delta["base"], first);
    assert_eq!(delta["lines"], json!([{"y": 1, "text": ""}]));
    let second = delta["revision"].as_u64().unwrap();
    term.process(b"\x1b[3;8H");
    let cursor = term.agent_frame(second);
    assert_eq!(cursor["lines"], json!([]));
    assert_eq!(cursor["cursor_x"], 7);
    assert_eq!(cursor["cursor_y"], 2);
    assert_eq!(cursor["base"], second);
    term.process(b"X");
    assert_eq!(
        term.agent_frame(second)["lines"],
        json!([{"y":2,"text":"       X"}])
    );
    let slow = term.agent_frame(first);
    assert_eq!(
        slow["lines"],
        json!([{"y":1,"text":""},{"y":2,"text":"       X"}])
    );
    assert_eq!(term.agent_frame(u64::MAX)["base"], 0);
    assert_eq!(term.agent_frame(first), slow);
}

#[test]
fn regions_use_visible_coordinates_and_keep_independent_deltas() {
    let mut term = terminal(3, 40);
    term.process("past\r\nzero\r\none 👩🏽‍💻\x1b[8mhidden\x1b[m\r\ntwo".as_bytes());
    let region = |since, start| {
        FrameRequest::options(since, &json!({"region":{"start":start,"count":4}})).unwrap()
    };
    let first = term.agent_frame(region(0, 1));
    assert_eq!(first["region"], json!({"start":1,"count":2,"clipped":true}));
    assert_eq!(
        first["lines"],
        json!([{"y":1,"text":"one 👩🏽‍💻"},{"y":2,"text":"two"}])
    );
    assert_eq!(term.cells.len(), 40);
    let rev = first["revision"].as_u64().unwrap();
    let empty = term.agent_frame(region(0, 511));
    assert_eq!(empty["region"], json!({"start":3,"count":0,"clipped":true}));
    assert_eq!(empty["lines"], json!([]));
    term.process(b"\x1b[1;1HX\x1b[2;1H\x1b[2K");
    let delta = term.agent_frame(region(rev, 1));
    assert_eq!(delta["base"], rev);
    assert_eq!(delta["lines"], json!([{"y":1,"text":""}]));
    assert_eq!(
        term.agent_frame(rev)["lines"],
        json!([{"y":0,"text":"Xero"},{"y":1,"text":""}])
    );
    assert_eq!(term.agent_frame(region(rev, 1)), delta);
    assert_eq!(term.cells.len(), 40);
    assert_eq!(term.dirty.len(), 3);
    term.process(b"\x1b[?1049h\x1b[2;1Halt");
    let alt = term.agent_frame(region(rev, 1));
    assert_eq!(alt["base"], 0);
    assert_eq!(alt["alternate"], true);
    assert_eq!(
        alt["lines"],
        json!([{"y":1,"text":"alt"},{"y":2,"text":""}])
    );
}

#[test]
fn command_events_are_ordered_non_consuming_and_independent_of_screen_changes() {
    let mut term = terminal(3, 40);
    let events = |since, after| FrameRequest {
        since,
        events_since: Some(after),
        ..FrameRequest::default()
    };
    term.process(b"exit 42, running, finished\x1b]133;D;42\x07");
    let initial = term.agent_frame(events(0, 0));
    assert_eq!(initial["event_seq"], 0);
    assert_eq!(initial["events"], json!([]));
    assert_eq!(term.agent_frame(events(0, 1))["events_reset"], true);
    let rev = initial["revision"].as_u64().unwrap();
    for &b in b"\x1b]133;C\x1b\\\x1b]133;D;0\x07\x1b]133;C\x07\x1b]133;D;256\x07" {
        term.process(&[b]);
    }
    let both = term.agent_frame(events(rev, 0));
    assert_eq!(both["lines"], json!([]));
    assert_eq!(both["event_seq"], 4);
    assert_eq!(both["events_lost"], 0);
    assert_eq!(both["events_reset"], false);
    assert_eq!(
        both["events"],
        json!([
            {"seq":1,"command":"running"}, {"seq":2,"command":"finished","exit_code":0},
            {"seq":3,"command":"running"}, {"seq":4,"command":"finished"}
        ])
    );
    assert_eq!(term.agent_frame(events(0, 4))["events"], json!([]));
    assert_eq!(
        term.agent_frame(events(0, 3))["events"],
        json!([{"seq":4,"command":"finished"}])
    );
    assert!(term.agent_frame(0).get("events").is_none());
    assert_eq!(term.agent_frame(events(rev, 0)), both);
    let restart = term.agent_frame(events(rev, u64::MAX));
    assert_eq!(restart["events_reset"], true);
    assert_eq!(restart["events"], both["events"]);
    for _ in 0..17 {
        term.process(b"\x1b]133;C\x07\x1b]133;D;255\x07");
    }
    let overflow = term.agent_frame(events(rev, 4));
    assert_eq!(overflow["event_seq"], 38);
    assert_eq!(overflow["events_lost"], 2);
    assert_eq!(overflow["events"].as_array().unwrap().len(), 32);
    assert_eq!(overflow["events"][0], json!({"seq":7,"command":"running"}));
    assert_eq!(
        overflow["events"][31],
        json!({"seq":38,"command":"finished","exit_code":255})
    );
    term.process(b"\x1b]133;A\x07\x1b]133;B\x07");
    let prompt = term.agent_frame(events(rev, 38));
    assert_eq!(prompt["exit_code"], 255);
    assert_eq!(
        prompt["events"],
        json!([
            {"seq":39,"command":"prompt"}, {"seq":40,"command":"editing"}
        ])
    );
    term.process(b"\x1bc");
    let reset = term.agent_frame(events(rev, 38));
    assert!(reset.get("command").is_none());
    assert_eq!(reset["events"], prompt["events"]);
}

#[test]
fn frames_mask_concealed_clusters_and_ignore_control_payloads() {
    let mut term = terminal(3, 80);
    let bytes = concat!(
        "\x1b]52;c;clipboard\x07\x1b]2;title\x1b\\\x1bPprivate\x1b\\",
        "\x1b]8;;https://invalid.example\x1b\\label\x1b]8;;\x1b\\",
        "\x1b[8mX界e\u{301}\x1b[28m!\x1b[31;41mhidden\x1b[m",
        "\r\nПривет 👩🏽‍💻 e\u{301}\u{302}λ\x1b[6n",
        "\r\nA\u{202e}B\u{202c}\u{e0041}\u{e007f}C"
    );
    for byte in bytes.as_bytes() {
        term.process(std::slice::from_ref(byte));
    }
    let frame = term.agent_frame(0);
    assert_eq!(
        frame["lines"],
        json!([
            {"y": 0, "text": "label    !"},
            {"y": 1, "text": "Привет 👩🏽‍💻 e\u{301}\u{302}λ"},
            {"y": 2, "text": "ABC"}
        ])
    );
}

#[test]
fn scroll_resize_and_screen_switch_force_replacement() {
    let mut term = terminal(2, 24);
    term.process(b"past\r\nb");
    let first = term.agent_frame(0)["revision"].as_u64().unwrap();
    term.process("\r\n👩🏽‍💻".as_bytes());
    let scrolled = term.agent_frame(first);
    assert_eq!(scrolled["base"], 0);
    assert_eq!(
        scrolled["lines"],
        json!([{"y":0, "text":"b"},{"y":1,"text":"👩🏽‍💻"}])
    );
    term.set_size(3.try_into().unwrap(), 30.try_into().unwrap())
        .unwrap();
    let resized = term.agent_frame(scrolled["revision"].as_u64().unwrap());
    assert_eq!(resized["base"], 0);
    assert_eq!(resized["rows"], 3);
    assert_eq!(resized["cols"], 30);
    term.process(b"\x1b[?1049hnew");
    let alt = term.agent_frame(resized["revision"].as_u64().unwrap());
    assert_eq!(alt["base"], 0);
    assert_eq!(alt["alternate"], true);
    assert_eq!(
        alt["lines"],
        json!([{"y":0, "text":"new"},{"y":1,"text":""},{"y":2,"text":""}])
    );
    term.process(b"\x1b[?1049l");
    let primary = term.agent_frame(alt["revision"].as_u64().unwrap());
    assert_eq!(primary["base"], 0);
    assert_eq!(primary["lines"], resized["lines"]);
}

#[test]
fn escaped_json_limit_never_acknowledges_an_incomplete_grid() {
    let mut term = terminal(50, 1024);
    term.process(&vec![b'"'; 23 * 1024]);
    let fits = term.agent_frame(0);
    assert!(fits.to_string().len() <= MAX_FRAME);
    let base = fits["revision"].as_u64().unwrap();
    term.process(&vec![b'\\'; 1024]);
    assert_eq!(term.agent_frame(0), json!({"error":"frame_too_large"}));
    let slice = term.agent_frame(
        FrameRequest::options(
            0,
            &json!({
                "region":{"start":23,"count":1},"events_since":0
            }),
        )
        .unwrap(),
    );
    assert_eq!(slice["lines"], json!([{"y":23,"text":"\\".repeat(1024)}]));
    assert_eq!(slice["events"], json!([]));
    let delta = term.agent_frame(base);
    assert_eq!(delta["base"], base);
    assert_eq!(delta["lines"].as_array().unwrap().len(), 1);
}

#[test]
fn checkpoint_round_trips_both_grids_history_styles_modes_and_clusters() {
    let mut source = terminal(3, 48);
    source.process(
        concat!(
            "\x1b]52;c;clipboard\x07\x1b]0;title\x07\x1b[6n\x1b[c",
            "\x1b[31mold界e\u{301}\u{302}\x1b[m\r\n",
            "main 👩🏽‍💻\r\n\x1b[38;5;173;48;2;2;3;4mcolored  \x1b[m\r\nend",
            "\x1b[?25l\x1b[?1049h\x1b[?25h",
            "\x1b[1;2;3;4;5;7;9;38;2;10;11;12;48;5;64mПривет 👩🏽‍💻e\u{301}\u{302}\x1b[m",
            "\x1b[?1h\x1b[?2004h\x1b[?1002h\x1b[?1004h\x1b[?1006h\x1b[=7u\x1b[?6h\x1b[2;9H"
        )
        .as_bytes(),
    );
    let checkpoint = source.checkpoint();
    let text = std::str::from_utf8(&checkpoint).unwrap();
    assert!(text.contains("old界e\u{301}\u{302}") && text.contains("main 👩🏽‍💻"));
    assert!(text.contains("\x1b[?2004h") && text.contains("\x1b[?1h"));
    for forbidden in ["clipboard", "title", "\x1b]", "\x07", "\x1b[6n", "\x1b[c"] {
        assert!(!text.contains(forbidden));
    }
    let mut restored = terminal(3, 48);
    restored.process(&checkpoint);
    // A renderer must not send a second response on attach, even when the
    // original byte stream contained both DSR and device attributes queries.
    unsafe extern "C" {
        fn ichor_drain_replies(handle: u64, bytes: *mut u8, len: usize) -> u64;
    }
    let mut replies = [0; 64];
    let mut drain = |term: &Terminal| unsafe {
        ichor_drain_replies(term.handle, replies.as_mut_ptr(), replies.len())
    };
    assert!(drain(&source) > 0);
    assert_eq!(drain(&restored), 0);
    for transition in [b"".as_slice(), b"\x1b[?1049l"] {
        source.process(transition);
        restored.process(transition);
        assert_same_screen(&mut source, &mut restored);
    }
}

#[test]
fn overflowing_checkpoint_keeps_newest_contiguous_history_tail() {
    let mut source = terminal(6, 32);
    let mut input = String::new();
    for line in 0..60 {
        input.push_str(&format!("hist-{line:02}\r\n"));
    }
    source.process(input.as_bytes());
    source.process(
        concat!(
            "\x1b[1S\x1b[?1049h\x1b[2;1Halt-screen\x1b[2;3r\x1b[?6h\x1b[3;2H",
            "\x1b[32m\x1b[?1h\x1b[?2004h\x1b[?1002h\x1b[=5u\x1b[?25l"
        )
        .as_bytes(),
    );
    let limit = super::checkpoint::LIMIT;
    let full = source
        .render(limit)
        .expect("full checkpoint fits")
        .into_bytes();
    let full_text = std::str::from_utf8(&full).unwrap();
    assert!(full_text.contains("hist-00"));
    assert!(full_text.contains("hist-59"));
    assert!(full_text.contains("alt-screen"));
    assert!(full_text.contains("\x1b[1S"));
    let mut starts = Vec::new();
    let mut last = Vec::new();
    for budget in [full.len() - 1, full.len() * 3 / 4] {
        let checkpoint = source
            .render(budget)
            .expect("tail checkpoint fits")
            .into_bytes();
        assert!(checkpoint.len() <= budget);
        assert!(checkpoint.len() < full.len());
        let text = std::str::from_utf8(&checkpoint).unwrap();
        assert!(text.contains("hist-59") && text.contains("alt-screen"));
        for mode in [
            "\x1b[?1h",
            "\x1b[?2004h",
            "\x1b[?1002h",
            "\x1b[=5u",
            "\x1b[?25l",
            "\x1b[2;3r",
            "\x1b[?6h",
            "\x1b[1S",
        ] {
            assert!(text.contains(mode), "missing {mode:?}");
        }
        let mut present = Vec::new();
        for line in 0..60 {
            if text.contains(&format!("hist-{line:02}")) {
                present.push(line);
            }
        }
        let first = *present.first().expect("history retained");
        assert!(first > 0 && first < 55, "expected a scrollback tail");
        assert_eq!(present, (first..60).collect::<Vec<_>>());
        starts.push(first);
        let mut restored = terminal(6, 32);
        restored.process(&checkpoint);
        let mut expected = source.agent_frame(0);
        let mut actual = restored.agent_frame(0);
        expected["revision"] = Value::Null;
        actual["revision"] = Value::Null;
        assert_eq!(expected, actual);
        assert_eq!(visible_cells(&source), visible_cells(&restored));
        // The restored tail is complete and stable: rendering it again with the
        // production limit reproduces the exact bytes without any partial row.
        assert_eq!(
            restored.render(limit).unwrap().as_bytes(),
            checkpoint.as_slice()
        );
        last = checkpoint;
    }
    assert!(
        starts[1] > starts[0],
        "tighter budget should drop older rows"
    );
    let mut restored = terminal(6, 32);
    restored.process(&last);
    source.process(b"\x1b[?1049l");
    restored.process(b"\x1b[?1049l");
    let mut expected = source.agent_frame(0);
    let mut actual = restored.agent_frame(0);
    expected["revision"] = Value::Null;
    actual["revision"] = Value::Null;
    assert_eq!(expected, actual);
    assert_eq!(visible_cells(&source), visible_cells(&restored));
}

// Inspect all styled cells explicitly. Agent text reads only need one row
// of scratch space and never retain a grid for an individual reader.
fn visible_cells(t: &Terminal) -> Vec<Cell> {
    let mut view = View::default();
    let revision = unsafe { ichor_active_view(t.handle, &mut view) };
    assert!(revision != 0 && t.valid(&view));
    let mut cells = vec![Cell::default(); (view.rows * view.cols) as usize];
    for (y, row) in cells.chunks_exact_mut(view.cols as usize).enumerate() {
        let ordinal = view.history_rows + y as u32;
        assert_eq!(
            unsafe { ichor_read_row(t.handle, ordinal, row.as_mut_ptr(), row.len()) },
            revision
        );
    }
    cells
}

fn assert_same_screen(source: &mut Terminal, restored: &mut Terminal) {
    let mut expected = source.agent_frame(0);
    let mut actual = restored.agent_frame(0);
    expected["revision"] = Value::Null;
    actual["revision"] = Value::Null;
    assert_eq!(expected, actual);
    assert_eq!(visible_cells(source), visible_cells(restored));
    assert_eq!(
        String::from_utf8(source.checkpoint()).unwrap(),
        String::from_utf8(restored.checkpoint()).unwrap(),
    );
}

#[test]
fn soft_wraps_keep_spaces_and_wide_gaps_across_history_and_reflow() {
    let mut source = terminal(3, 4);
    source.process("ab  中z\r\nWXYZ\r\nabc❤️!\r\nabc界X".as_bytes());
    let bytes = source.checkpoint();
    let text = std::str::from_utf8(&bytes).unwrap();
    assert!(
        text.contains("ab  中z\r\nWXYZ\r\nabc❤️!\r\nabc界X"),
        "{text:?}"
    );
    let mut restored = terminal(3, 4);
    restored.process(&bytes);
    assert_same_screen(&mut source, &mut restored);
    for term in [&mut source, &mut restored] {
        term.set_size(6.try_into().unwrap(), 14.try_into().unwrap())
            .unwrap();
    }
    assert_same_screen(&mut source, &mut restored);
    let frame = restored.agent_frame(0);
    assert_eq!(frame["lines"][0]["text"], "ab  中z");
    assert_eq!(frame["lines"][1]["text"], "WXYZ");
    assert_eq!(frame["lines"][2]["text"], "abc❤️!");
    assert_eq!(frame["lines"][3]["text"], "abc界X");
}

#[test]
fn both_buffers_resume_their_own_pen_margins_origin_and_pending_wrap() {
    let mut source = terminal(5, 4);
    source.process(
        concat!(
            "top\r\nab  中\r\n\x1b[5;1Hend",
            "\x1b[2;4r\x1b[?6h\x1b[3;1H\x1b[32mab中\x1b[0;1;38;2;5;6;7;48;5;38m\x1b[=5u",
            "\x1b[?1049halt\r\n2222\r\n3333\r\n4444\r\nlast",
            "\x1b[3;5r\x1b[?6h\x1b[3;2H\x1b[3;4;31;44m\x1b[=9u"
        )
        .as_bytes(),
    );
    let mut restored = terminal(5, 4);
    restored.process(&source.checkpoint());
    assert_same_screen(&mut source, &mut restored);
    for input in [b"\nZ".as_slice(), b"\x1b[?1049l", b"Q"] {
        source.process(input);
        restored.process(input);
        assert_same_screen(&mut source, &mut restored);
    }
    let q = visible_cells(&restored)[12];
    assert_eq!(q.scalar, u32::from('Q'));
    assert_eq!(q.fg, 0x02050607);
    assert_eq!(q.bg, 0x01000026);
    assert_eq!(q.flags, 1);
    assert_eq!(restored.agent_frame(0)["lines"][4]["text"], "end");
}

#[test]
fn resized_hidden_primary_and_widened_alternate_keep_physical_rows() {
    let mut source = terminal(4, 4);
    source.process("abcde界Z\r\n12345 中\x1b[?1049habcdef".as_bytes());
    source
        .set_size(5.try_into().unwrap(), 6.try_into().unwrap())
        .unwrap();
    let mut restored = terminal(5, 6);
    restored.process(&source.checkpoint());
    assert_same_screen(&mut source, &mut restored);
    for term in [&mut source, &mut restored] {
        term.process(b"\x1b[?1049l");
    }
    assert_same_screen(&mut source, &mut restored);
    for term in [&mut source, &mut restored] {
        term.set_size(5.try_into().unwrap(), 15.try_into().unwrap())
            .unwrap();
    }
    assert_same_screen(&mut source, &mut restored);
    assert_eq!(restored.agent_frame(0)["lines"][0]["text"], "abcde界Z");
    assert_eq!(restored.agent_frame(0)["lines"][1]["text"], "12345 中");
}

#[test]
fn resume_insert_and_disabled_wrap_at_the_right_margin() {
    let mut source = terminal(1, 4);
    source.process(b"abcd\x1b[?7l\x1b[4h\x1b[35m");
    let mut restored = terminal(1, 4);
    restored.process(&source.checkpoint());
    for input in [b"X".as_slice(), b"\x1b[1;2HY"] {
        source.process(input);
        restored.process(input);
        assert_same_screen(&mut source, &mut restored);
    }
    assert_eq!(restored.agent_frame(0)["lines"][0]["text"], "aYbc");
}

#[test]
fn soft_wraps_survive_narrow_screens_blank_continuations_and_new_output() {
    for cols in 1..=9 {
        for rows in [1, 2, 5] {
            let mut source = terminal(rows, cols);
            let mut restored = terminal(rows, cols);
            source.process("🏇e\u{301}x\x1b[44m ❤️a中a\x1b[m\r\n\r\nab  c👩🏽‍💻".as_bytes());
            restored.process(&source.checkpoint());
            assert_same_screen(&mut source, &mut restored);
            for term in [&mut source, &mut restored] {
                term.process(b"X\r\n");
                term.process(&vec![b' '; cols as usize + 1]);
            }
            restored.process(&source.checkpoint());
            for term in [&mut source, &mut restored] {
                term.process(b"Z");
                term.set_size(6.try_into().unwrap(), 16.try_into().unwrap())
                    .unwrap();
            }
            assert_same_screen(&mut source, &mut restored);
        }
    }
}

#[test]
fn fresh_rows_and_erased_background_do_not_expand_on_restore() {
    let mut source = terminal(2, 5);
    source.process(b"past\r\nabc\r\nx\x1b[41m\x1b[K\x1b[m");
    source
        .set_size(5.try_into().unwrap(), 5.try_into().unwrap())
        .unwrap();
    let mut restored = terminal(5, 5);
    restored.process(&source.checkpoint());
    assert_same_screen(&mut source, &mut restored);
    for term in [&mut source, &mut restored] {
        term.set_size(5.try_into().unwrap(), 8.try_into().unwrap())
            .unwrap();
    }
    assert_same_screen(&mut source, &mut restored);
    let mut widened = terminal(5, 8);
    widened.process(&source.checkpoint());
    assert_same_screen(&mut source, &mut widened);
    let cells = visible_cells(&widened);
    assert_eq!(cells[2 * 8 + 4].bg, 0x01000001);
    assert_eq!(cells[2 * 8 + 5].bg, 0);
}

#[test]
fn width_one_reflow_checkpoint_keeps_the_original_wide_scalar() {
    let mut source = terminal(4, 4);
    source.process("A中B".as_bytes());
    source
        .set_size(4.try_into().unwrap(), 1.try_into().unwrap())
        .unwrap();
    let checkpoint = source.checkpoint();
    let mut narrow = terminal(4, 1);
    narrow.process(&checkpoint);
    assert_same_screen(&mut source, &mut narrow);
    source
        .set_size(4.try_into().unwrap(), 4.try_into().unwrap())
        .unwrap();
    let mut restored = terminal(4, 4);
    restored.process(&source.checkpoint());
    assert_same_screen(&mut source, &mut restored);
}
