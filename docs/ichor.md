# ICHOR in NEKYIA

[ICHOR](https://github.com/Neky777/ichor/tree/174973f5ce8290b71b29e5a359758dd524f9f456) is the default engine for local, remote and worker panes in Alpha 117. The Mac draws through Metal. New Rust holders use headless ICHOR for screen recovery, [worker attention hints](agents.md#worker-prompts-and-quiet-terminals) and [explicit worker reads](agents.md#inspect-a-live-worker). The desktop attach protocol is unchanged. A running holder keeps its original parser until the process exits.

The renderer introduced in ICHOR 0.10 grows its glyph atlas on demand, skips redundant Metal frames and compacts archived styles and cluster tails. See the [offscreen measurements and limits](https://github.com/Neky777/ichor/blob/174973f5ce8290b71b29e5a359758dd524f9f456/docs/alpha50.md).

When the complete replay exceeds the 8 MiB attach queue, new ICHOR holders reserve room for screen state, cursor and modes, then retain the newest consecutive history rows that fit. This also works when a full-screen program has hidden the primary screen. The limit applies to the serialized replay, including headers. Earlier history can still be missing after reattachment.

The core supports tab stops, cursor save and restore, mode queries and combining marks during reflow. The focused view supports ⌘A, ⌘C and ⌘V on Russian and Latin keyboard layouts. The host still handles attachments. The 16-scalar limit per cell remains.

## Terminal updates in 0.13

The engine handles common color and cursor sequences directly when the final byte is available. Split input continues through the streaming parser. When only the window height changes, contiguous rows can stay in place even while a full-screen program hides the primary grid. See the [replay and resize measurements](https://github.com/Neky777/ichor/blob/174973f5ce8290b71b29e5a359758dd524f9f456/docs/engine-013.md). These measurements cover in-memory terminal work.

## Scrolling and edits in 0.12

The [0.12 viewport](https://github.com/Neky777/ichor/blob/174973f5ce8290b71b29e5a359758dd524f9f456/docs/viewport.md) retains matching Metal tiles when the terminal scrolls. It rechecks exposed rows, cursor and selection damage. The parser moves row ownership inside a scrolling region, so a pinned header and prompt can stay in place. The native row writer borrows its cell slice once. Editing a line preserves the suffix when a wide glyph touches a deletion boundary.

Hidden terminals finish parsing the pending burst before a footer sample. A confirmed reply supersedes an older sample. The desktop updates the SwiftTerm grid dimensions during live resize even while ICHOR covers the fallback view. A hidden pane switching to SwiftTerm starts its Metal renderer on reveal. When a shell exits under ICHOR, the last screen stays readable and scrolling can start the fallback renderer on demand.

The [Alpha 91 comparison](performance.md) separates parser throughput, desktop memory and keyboard presentation. A running session can still use the previous holder alongside the new desktop renderer.

## Keyboard echo and scrolling

ICHOR 0.11 draws an echo as soon as an update moves the cursor or damages its row within 50 ms of a key. This heuristic never inserts speculative characters. The view can bypass vertical sync during a typing burst. This can reduce latency at the cost of less even frame spacing and possible tearing. The next draw after 120 ms without a qualifying echo returns to synchronized presentation. Wheel input, mouse presses, focus loss and leaving the live grid end the burst. Ordinary output still follows the display link.

Small reversals on a trackpad keep their signed distance inside a row. The partial cell below the grid no longer changes the distance needed for one line. Resizing only the height keeps retained history and selections in place. Changing the column count still rewraps the text and resets the viewport.

## Switch renderers

- Open the terminal's **…** menu and choose **Switch to SwiftTerm** or **Switch to ICHOR**. The override lasts for the current attachment. The process, keyboard focus and unsent input stay with the same terminal.
- **Settings → Terminal → Terminal Engine** updates open panes and saves the choice for future attachments. Resetting the Terminal section restores ICHOR.
- Press **⌘F** in an ICHOR pane to search its screen and retained history. Use **⌘G** or **⇧⌘G** to move between matches. The search field owns text input while focused. **Esc** closes it and returns to the previous reading position. The pane stays on ICHOR and the terminal selection stays independent.
- For incomplete VT features or a visual discrepancy, switch the affected pane to SwiftTerm. Include the command and the smallest safe reproduction in the report.

Width changes reflow primary text and retained history across soft wraps. The alternate screen keeps physical coordinates. Double-click a wrapped path or triple-click a logical line to select it. Copy preserves explicit newlines. A clean row can reuse its Metal glyph instances. An idle visible pane can draw immediately after typing. During sustained output a display link presents the latest grid at the screen cadence. It pauses after an empty tick and rebinds on a screen change. Two Metal drawables bound the queue. The first frame is submitted after layout even when another window covers the terminal.

If two launches of this build end unexpectedly within the first 45 seconds and both started within five minutes, the next launch temporarily uses SwiftTerm. A clean quit or 45 seconds of uptime clears the launch marker. The preference remains unchanged. This fallback responds to early exits, including forced quits, without identifying their cause.

A pane hidden or covered for two seconds can release its Metal surface and glyph atlas while continuing to parse output. Returning recreates the surface from the current grid. Supported emoji use the Mac's color fonts. Keypad and extended function keys have distinct encodings when the application requests disambiguation. Unicode cluster handling remains heuristic.

## Build the desktop

The standard `bash scripts/desktop.sh --alpha` build links both static libraries from the checkout below. A missing ICHOR checkout stops that build. Use `NEKYIA_SWIFTTERM_ONLY=1` for a compatibility build without the dependency or renderer controls.

## Build with TALOS

The default build uses Blood 0.0.25. Alpha 117 also accepts a profiled ICHOR library from [TALOS 0.5.0](https://github.com/Neky777/talos/tree/728366f197b29bf9e5d7574db63d009e01ad60cf). Both variants use the same Blood implementation, Swift desktop, ICHOR 0.13 Metal view and Rust session code. The selected static library goes into the desktop and the Mac session helper. Linux helpers keep their usual builds. End users need no compiler.

Use the [pinned ICHOR checkout](development.md) for the Mac renderer and reference header. The renderer projects the default background over blank cells and margins while preserving explicit CLI backgrounds. The profiled TALOS library retains the original [compiler input](https://github.com/Neky777/ichor/tree/e80ecc64ab2ec77d4d0276e3eb8cbdb2e61ea174). The Blood sources and ABI are unchanged. Use that compiler input in a separate checkout for training. Follow the [TALOS ICHOR instructions](https://github.com/Neky777/talos/blob/728366f197b29bf9e5d7574db63d009e01ad60cf/ICHOR.md) to train and verify a fresh candidate with `make ichor-rc`. Pick a new `RC_DIR` for each run to keep previous builds available for comparison. For example, use `RC_DIR=build/ichor-rc5` in TALOS. From the NEKYIA root, point `RC` at the resulting directory containing `libichor.a`, `ichor.h` and `manifest.json`.

```sh
RC=/absolute/path/to/talos/build/ichor-rc5
NEKYIA_TALOS_RC="$RC" bash scripts/desktop.sh --alpha
build/release/NEKYIA.app/Contents/MacOS/NekyiaDesktop --check-ichor
```

[The verifier](../scripts/verify-talos.py) checks the pinned revision, local source status, all Blood inputs, TALOS compiler ID, both generated C headers and the archive digest. The digest covers the exact Blood sources, including the package version. By default the archive must match the [measured profile](https://github.com/Neky777/talos/blob/728366f197b29bf9e5d7574db63d009e01ad60cf/bench/results/v05-library-repeat.json). Independent profile training can produce another digest. Only for a separately reviewed local build, supply its trusted lowercase SHA-256 in `NEKYIA_TALOS_SHA256` together with `NEKYIA_TALOS_RC`. Never derive the expected digest from an untrusted download. The build stops on a mismatch.

Check **NEKYIA → About NEKYIA** for the compiler used by the current desktop. The signed bundle records the archive SHA-256 under `NEKYIAIchorArchive`. Existing holders keep the binary they started with, even after the desktop reconnects. To rebuild with the original compiler, unset both TALOS variables and run `bash scripts/desktop.sh --alpha`. Switching the renderer from the terminal menu is independent of compiler selection.

### Compare the two apps

These commands use the pinned archive. Run them on an awake Mac with the display visible. Keep both builds on the same source revision. The default run alternates the launch order across four rounds. Diagnostic apps go in separate directories and have distinct bundle IDs. Run them through the script so the benchmark starts before workspace initialization.

```sh
unset NEKYIA_TALOS_RC NEKYIA_TALOS_SHA256
bash scripts/desktop.sh --alpha --terminal-bench
NEKYIA_TALOS_RC="$RC" bash scripts/desktop.sh --alpha --terminal-bench
python3 scripts/compare-ichor.py > build/bench/comparison.json
```

Each process discards five warm-ups and verifies the complete echoed line after 36 measured inputs. The quiet case uses one visible terminal. The busy cases add 9 or 19 headless Mac holders to a visible terminal that updates a row roughly every 4 ms. Each background shell sends a checked 640-byte ANSI response at a target rate of 125 Hz. The fixture runs without agent accounts or project data. Only one pane renders on screen.

For a fixed amount of work, run the existing holder benchmark against each helper. Alternate which app goes first across four pairs. The benchmark checks the output marker and reconnects to the same shell in every session.

```sh
for flavor in blood talos; do
    python3 scripts/bench-holders.py "build/bench/$flavor/NEKYIA.app/Contents/MacOS/nekyia-session" \
        --counts 20 --lines 12000 --idle 0.3
done
```

### Alpha 73 measurements

[Paired release results and individual samples](benchmarks/alpha-73.json) on an M1 Pro with a 120 Hz display. The two instrumented apps use the same TALOS 0.4.0-rc1 library. Each row pools two runs of 36 measured keys per release in alternating order. P50 and p95 use nearest rank. Each run also checked the exact echo, including five warmup keys. All 432 measured keys completed with no reported dropped presentations in the comparison. A covered window interrupted an earlier comparison, which was excluded in full.

| Terminals | Alpha 68 p50 / p95 (ms) | Alpha 73 p50 / p95 (ms) | Desktop CPU, 68 → 73 (% of one core) | Desktop RSS, 68 → 73 (MiB) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 23.37 / 27.22 | 8.67 / 24.60 | 4.84 → 3.73 | 58.06 → 58.54 |
| 10 | 29.13 / 33.12 | 12.49 / 34.69 | 14.90 → 11.40 | 61.31 → 62.02 |
| 20 | 28.72 / 33.23 | 13.14 / 29.92 | 14.29 → 11.34 | 61.49 → 61.94 |

Times start just before a synthetic AppKit key event and end at Metal's presentation timestamp. They exclude the physical keyboard, panel scanout and model inference. A single terminal is quiet. The larger cases combine one visible terminal drawing ANSI updates with 9 or 19 busy headless PTYs. At 20 terminals the PTYs delivered 117.0 and 115.2 verified updates per second per PTY, respectively. The measurement excludes additional visible panes and hidden desktop views. Desktop CPU covers the measured interval through teardown. RSS uses the median peak across runs, sampled at about 50 ms. Both exclude child processes.

Median latency improved across all three cases. At 10 terminals p95 rose by 1.58 ms. At 20 terminals p95 to reach the desktop mailbox increased from 6.35 to 13.13 ms even as p95 to presentation fell. The sample is too small to establish tail behavior or a memory saving. The 20-terminal Alpha 73 median times since the key were 0.96 ms at the mailbox, 0.99 ms at draw entry, 3.19 ms after drawable acquisition, 3.25 ms after submission returned, 3.79 ms at GPU completion and 13.14 ms at presentation. These are independent percentiles. Subtract timestamps for the same key to obtain stage durations.

To reproduce, save the signed instrumented Alpha 68 TALOS bundle before building Alpha 73 in the same directory. The baseline requires the historical Alpha 68 source and its matching ICHOR checkout. This snapshot omits those earlier builds. Keep both bundles intact. Use the same profiled archive for both. From the current checkout run

```sh
NEKYIA_TALOS_RC="$RC" bash scripts/desktop.sh --alpha --terminal-bench
python3 scripts/compare-ichor.py --baseline-app /path/to/alpha68/NEKYIA.app --rounds 2
```

The recorded file combines the three `--terminals` selections. The optional probe records host-relative times only. Normal builds have no terminal benchmark entry point.

### Alpha 68 measurements

[Recorded samples and archive hashes](benchmarks/alpha-68.json) from an M1 Pro on macOS 27.0.1 with a 120 Hz display. The comparison used signed, instrumented release builds. The Mac remained in ordinary use. These measurements cover PTY echo and presentation. They exclude the physical keyboard, panel scanout, model inference and background rendering.

| Terminals | Compiler | Keys | Key to frame p50 / p95 (ms) | Desktop CPU (% of one core) | Desktop RSS (MiB) | Background Hz per PTY |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 1 | Blood | 144 | 23.33 / 27.86 | 3.83 | 58.28 | — |
| 1 | TALOS | 144 | 22.71 / 26.17 | 3.44 | 58.02 | — |
| 10 | Blood | 144 | 30.40 / 39.72 | 16.30 | 61.41 | 117.3 |
| 10 | TALOS | 144 | 30.46 / 38.81 | 17.41 | 61.55 | 115.9 |
| 20 | Blood | 288 | 29.78 / 38.04 | 12.56 | 61.39 | 114.5 |
| 20 | TALOS | 288 | 30.14 / 39.51 | 13.97 | 61.28 | 114.7 |

All 1,152 measured inputs completed with zero reported drops. Timings use the nearest rank across individual keys. Other columns show medians across runs. CPU covers the desktop from the first measured key through teardown. RSS shows the maximum sampled at roughly 50 ms intervals within each run. CPU and RSS exclude the holders and shells.

We repeated the 20-terminal comparison with `--terminals 20` because the first four pairs showed a gap in p95. Blood and TALOS respectively measured 35.61 and 40.25 ms in the first series, then 38.86 and 35.48 ms in the second. Both series contribute to the table. Background senders skip missed deadlines. System load varied, and neither build showed a consistent advantage in busy frame latency.

For the separate fixed-output test, each of 20 local session helpers handled 12,000 lines. Median CPU time per helper across four runs fell from **29.30 to 27.01 ms** with TALOS (7.8%). Median elapsed time for the full batch changed from 371 to 370 ms. The median peak sum of sampled RSS was 67.36 MiB with Blood and 66.39 MiB with TALOS. Shared pages can contribute to multiple processes. These CPU savings apply to the helper workload alone. The main desktop used slightly more CPU in both busy cases.

## Try a disposable shell

Use the [desktop build prerequisites](development.md) plus Blood 0.0.25 and access to the public ICHOR repository. Resolve Swift dependencies before building. By default the two checkouts are siblings. Set `ICHOR_ROOT` to use a different directory. The build reads `BLOOD`, `.work/toolchain/blood` in the ICHOR checkout or `blood` on PATH.

```sh
# From the NEKYIA repository root, with a fresh sibling checkout
git clone https://github.com/Neky777/ichor.git ../ichor
git -C ../ichor checkout --detach 174973f5ce8290b71b29e5a359758dd524f9f456
swift package resolve
bash scripts/ichor.sh --check-ichor
build/NekyiaIchorLab --ichor-lab
```

For an existing checkout, use the matching revision in a clean worktree. Run `bash scripts/ichor.sh` to build and open the lab in one step. The script keeps an executable in `build/NekyiaIchorLab`. Always pass `--ichor-lab` to that executable for the isolated shell.

The lab opens a new `/bin/zsh -f -i` in the home directory. Its shell can run real commands. It starts before the workspace host initializes and never attaches to a saved session. It does not replace an app bundle or start a server. Type `echo $$`, switch between **SwiftTerm** and **ICHOR** in the title bar and repeat the command. The shell PID stays the same. Try scrolling, selecting and copying a path or a line of multilingual text. Close the lab with ⌘W or `exit`.

The noninteractive check starts a disposable PTY and verifies that only the selected parser receives live output. It sends horizontal, diagonal and vertical scroll events directly to the embedded terminal, changes engines twice, sends text and Return, and checks the Unicode result. A burst larger than the mailbox and a simulated rendering failure exercise two independent recovery paths.

## Ownership and fallback

- [SessionChannel](../Sources/Desktop/SessionChannel.swift) frames the output on a serial queue. [IchorMirror](../Sources/Desktop/IchorMirror.swift) limits each feed to 64 KiB. Visible panes schedule delivery immediately. Hidden and detached surfaces group small writes with a single 24 ms deadline per burst. Resizing, revealing, detaching and switching renderers flush pending output. A full queue drains before the reader submits the rest of the packet. The Rust PTY holder keeps its separate recovery screen while the window is closed.
- The active desktop parser receives the next bytes. In ICHOR mode the AppKit control still owns keyboard focus, layout, menus and file drops. It forwards text composition, keys and mouse events to the native view. Keyboard bytes, bracketed paste and protocol replies use the same ordered session writer. Paste a screenshot to attach a file through the existing project workflow.
- The overview and agent activity indicators read the active grid. The view resolves explicit OSC 8 links and visible web addresses through the host click policy. Hold Option to select text in a mouse-aware program.
- On a switch, NEKYIA copies the primary and alternate screens, cursor, common input modes and up to 1,200 physical history rows. It reconstructs cells without replaying the original command stream. The PTY still owns the pending command. Older history, selection, view position, embedded link metadata, partial escape sequences and the keyboard mode stack do not transfer. The configured scrollback limit applies again to new output.
- A renderer failure hands the screen to SwiftTerm and routes subsequent output there for that attachment. A later attachment uses the configured default. Changing the renderer leaves the underlying local or remote holder running.

The [ICHOR 0.8 measurements](https://github.com/Neky777/ichor/blob/17882e2a23f73b8e7808d941ac71b81e84781717/docs/alpha35.md) cover compact history, resizing and an agent-style VT replay against three adapters. For protocol coverage see the [0.6 compatibility notes](https://github.com/Neky777/ichor/blob/17882e2a23f73b8e7808d941ac71b81e84781717/docs/alpha25.md). The ownership experiments separate in-memory replay from interprocess delivery. A visible pane still parses its own stream. Sending grid patches over a socket increased traffic during scroll in the experiment.

## Measure a build

Run from the repository root on a Mac with an awake display and the pinned ICHOR checkout. Keep the test panel visible. These opt-in scripts use disposable sessions and do not send prompts to providers.

```sh
bash scripts/bench-terminal.sh
python3 scripts/bench-holders.py engine/target/release/nekyia-session --lines 12000
```

### Key event to displayed echo

The first command builds a diagnostic desktop with `NEKYIA_TERMINAL_BENCH`. Normal app builds exclude the entry point and SwiftTerm measurement hook. The probe injects an AppKit key event into the terminal's key handler. The character goes through the app socket, the Rust holder, kernel PTY echo, the app's input mailbox and the selected renderer. Timing ends at the Metal drawable's presentation timestamp for the corresponding cursor advance. The test verifies the final line. Physical keyboard latency, panel scanout and model inference are outside this interval.

Here are median and 95th percentile times in milliseconds for one run per condition on the same M1 Pro with a 120 Hz display. Each run uses five warm-ups followed by 36 samples. The Alpha 21 baseline uses the earlier holder and renderer with the same instrumentation. All eight runs reported zero dropped samples.

| Desktop | Renderer | Quiet p50 | Quiet p95 | Updating p50 | Updating p95 |
| --- | --- | ---: | ---: | ---: | ---: |
| Alpha 21 | ICHOR | 23.18 | 31.47 | 30.52 | 42.63 |
| Alpha 21 | SwiftTerm | 31.29 | 34.38 | 30.35 | 49.45 |
| Alpha 25 | ICHOR | 24.29 | 27.03 | 29.11 | 33.17 |
| Alpha 25 | SwiftTerm | 30.54 | 34.16 | 30.11 | 33.89 |
| Alpha 35 | ICHOR | 21.40 | 25.25 | 30.72 | 33.33 |
| Alpha 35 | SwiftTerm | 29.38 | 34.08 | 30.16 | 35.48 |

In the updating case the child rewrites one row below the input line after each 4 ms poll timeout. In this sample both renderers had similar medians under load. Alpha 35 gave ICHOR a lower quiet median than Alpha 25, while its busy median rose by 1.61 ms. All four Alpha 35 conditions returned 36 samples without a drop. The 16 ms target is still open. Scheduling, display cadence and other system activity can change these small-sample results.

### Concurrent PTY holders

The second command starts real holders attached to scripted shells, validates output markers, reconnects to the same children and cleans up each fixture. The following figures measure only the macOS holder processes via libproc. They exclude the shells, CLI models, Metal and the desktop. A sampled RSS maximum may miss a brief peak. Summing RSS can count shared pages more than once.

Alpha 35

| Holders | Idle RSS sum, MiB | Largest busy holder, MiB | Busy CPU per holder, ms | Busy wall time, s |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 2.2 | 2.9 | 27.5 | 0.03 |
| 4 | 8.8 | 2.9 | 32.8 | 0.09 |
| 16 | 35.3 | 3.4 | 27.8 | 0.29 |
| 32 | 70.5 | 3.5 | 27.1 | 0.58 |

The Alpha 25 sample at 32 holders measured 70.3 MiB idle RSS, 3.7 MiB for the largest busy holder and 29.1 ms busy CPU per holder. This workload showed essentially flat idle memory. The separate headless history benchmark benefits most when many lines previously occupied full-width rows.

This run used 80 × 24 terminals and 12,000 synthetic lines per holder. CPU counters showed no measurable increase in the one-second idle sample. This short window does not characterize long-term energy use.
