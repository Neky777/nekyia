# Desktop responsiveness

[Developer guide](README.md) / NEKYIA 2.0.0-alpha.117 · Build 179

## Alpha 117 compared with Alpha 116

[Measurements and build IDs](benchmarks/alpha-117.json) · [Verification checklist](verification-117.md) · [Terminal engine](ichor.md)

Both builds ran on a 16 GiB M1 Pro Mac at 120 Hz with the same ICHOR 0.13 archive built by TALOS 0.5.0. The baseline is build 178 at `98853414`. Terminal and panel numbers come from development builds before the last Team and Canvas edits, labeled `intermediate`. Only the standalone holder results use the final signed binaries. Times are in milliseconds, rounded to two decimals in the tables. The data file retains six decimal places for timing samples.

### Key event to presentation

The longer run shown here used twelve pairs per load. The data file also includes a six-pair run. The app running first alternated between pairs. Each run sent five warm-up events and measured 36 synthetic key events through a live terminal. The timer stops at the presentation timestamp for the frame containing the echo. Ten and twenty terminals include nine or nineteen additional PTYs generating output. Percentiles use the nearest rank. Each build presented all 1,296 measured keys in the longer run.

| Terminals | Samples per build | 178 p50 / p95 | 179 p50 / p95 |
| ---: | ---: | ---: | ---: |
| 1 | 432 | 9.61 / 16.33 | 10.05 / 15.55 |
| 10 | 432 | 14.34 / 21.84 | 14.03 / 21.40 |
| 20 | 432 | 14.92 / 27.02 | 14.55 / 25.66 |

### Window operations

The signed desktop apps ran four pairs in ABBA ABBA order. Desk tests time synchronous AppKit layout with transitions disabled. Canvas waits for WebKit to confirm the cards and mounted preview. Rows with ten or fewer samples show only the median. These short confirmation runs cannot establish a general speed advantage.

| Operation | Samples per build | 178 median / p95 | 179 median / p95 |
| --- | ---: | ---: | ---: |
| Desk ↔ project, sidebar visible | 80 | 5.31 / 6.23 | 5.22 / 6.18 |
| Desk ↔ project, sidebar hidden | 80 | 3.15 / 3.72 | 3.14 / 3.58 |
| Settings construction and layout | 20 | 33.39 / 52.06 | 33.07 / 50.18 |
| First Canvas open | 4 | 247.41 | 252.28 |
| Canvas reopen | 40 | 28.42 / 33.61 | 29.05 / 33.80 |
| Canvas reopen during terminal output | 44 | 27.66 / 32.07 | 27.77 / 33.84 |

### Concurrent shells and large boards

With 1, 4, 16 and 32 holders, each shell printed 40,000 lines. The probe checked output, reattachment and cleanup. At 32 holders, output took 1.996 s on 178 and 1.927 s on 179. Peak aggregate idle RSS was 69.8 and 70.6 MiB. Neither recorded CPU time during the one-second idle sample. This was one run per configuration and used local shells without providers.

The WebKit checks also exercised 1,000 and 4,096 cards. Both builds restored the same camera position and zoom after reopening. Pan and zoom endpoints matched in both test orders. These are correctness checks. Their timings include concurrent build activity.

### Repeat on a Mac

Build [instrumented copies](ichor.md#compare-the-two-apps) of both revisions in separate directories with the same library. Run from the new checkout. Set `OLD` to the path of the build 178 checkout and keep the desktop visible. Run each command separately.

```sh
python3 scripts/compare-ichor.py --rounds 12 --baseline-app "$OLD/build/bench/talos/NEKYIA.app"
python3 scripts/compare-ui.py "$OLD/build/release/NEKYIA.app" build/release/NEKYIA.app --rounds 4
for root in "$OLD" "$PWD"; do
    python3 scripts/bench-holders.py "$root/build/release/NEKYIA.app/Contents/MacOS/nekyia-session" --counts 1,4,16,32 --lines 40000 --timeout 60
    node "$root/scripts/check-art-camera.cjs"
done
node scripts/check-art-paint.cjs "$OLD" --rounds 2
```

The Canvas checks require Playwright with WebKit. The camera script's optional reference path targets a much older full-layout format. Run it independently on each of these two revisions.

## Alpha 91 compared with Alpha 90

[Raw timings, build IDs and archive hashes](benchmarks/alpha-91.json) · [Terminal engine](ichor.md) · [Earlier measurements](#alpha-80)

Both versions ran on the same M1 Pro Mac with a 120 Hz display. Alpha 90 used ICHOR 0.11 and TALOS 0.4.0-rc1. Alpha 91 used ICHOR 0.12 and TALOS 0.4.0-rc3. This measures the combined change in the two applications. The workloads use disposable projects, local PTYs and synthetic data. No model calls are involved. Timing varies with system load.

### Working across projects

A denotes Alpha 90 and B denotes Alpha 91. The two signed apps ran in alternating pairs for four rounds in the order ABBA ABBA. The table uses the repeat with automatic foreground activation after 950 ms for each process. The raw file also includes the initial run, which needed a separate foreground helper. The Overview and shell probes ran in ABBA BAAB order, as did the one- and twenty-holder tests. Each desktop fixture started with three shells and brought the workspace to 50 projects with 50 text cards in one project. Numbers are **median / p95 in milliseconds** across all samples from each build. The first canvas opening has just four samples, so only the median is shown.

| Operation | Samples per build | Alpha 90 | Alpha 91 |
| --- | ---: | ---: | ---: |
| Desk ↔ project, sidebar visible | 80 | 9.20 / 10.92 | 4.13 / 4.96 |
| Desk ↔ project, sidebar hidden | 80 | 7.51 / 8.55 | 2.21 / 2.53 |
| Settings construction and initial layout | 20 | 38.19 / 50.23 | 22.65 / 34.18 |
| First canvas open | 4 | 224.30 | 219.57 |
| Canvas reopen | 40 | 27.95 / 31.69 | 27.07 / 30.65 |
| Canvas reopen during terminal output | 44 | 26.13 / 32.03 | 26.05 / 33.41 |

Desk timing ends after synchronous AppKit layout with transitions disabled. Canvas timing ends when WebKit confirms the 50 cards and a mounted preview. It includes the round trip to the web view. P95 uses the nearest rank. Only the [terminal input probe](#terminal-input) measures frame presentation.

Keeping unchanged controls in place cuts the synchronous switch time in both sidebar modes. Settings builds the first section immediately and builds the others when opened. The first time a user visits another section still includes its setup cost. Canvas reopening remains close to 27 ms in both builds.

### Overview and terminal setup

Alpha 90 predates these two probes. A local rebuild added the same timed fixture code and a way to call its existing Overview refresh. The older build skips checks for functionality it lacks. Alpha 91 runs additional correctness checks after the timed steps. Each app ran four times.

| Operation | Unit | Alpha 90 median | Alpha 91 median |
| --- | --- | ---: | ---: |
| Overview refresh, synchronous part | ms | 12.05 | 0.17 |
| Overview refresh, observed by WebKit | ms | 31.82 | 23.10 |
| Show the desk while adding 17 shells | ms | 128.88 | 87.35 |
| Show the desk to 20 ready PTYs | ms | 180.61 | 131.20 |
| Desktop footprint on first 20 ready PTYs | MiB | 174.96 | 165.56 |
| Desktop footprint 2.45 seconds later | MiB | 143.98 | 135.39 |
| SwiftTerm render loops while ICHOR is active | count | 20.00 | 0.00 |
| First switch to SwiftTerm | ms | 2.08 | 5.11 |
| Switch back to ICHOR | ms | 2.02 | 2.28 |

Overview creates 50 local projects with 50 fixture files each, changes a visible field and checks when the page consumes it. The 40 timed updates per build exclude two warmups per process. The WebKit check polls at 8 ms intervals. The separate 20-shell fixture checks unique shell IDs and visible output across a renderer change. The footprint is the desktop process’s physical footprint at two sample points. It excludes independent holder and WebKit processes.

Overview now builds and encodes updates off the main thread. Waiting for WebKit is still the larger part of the refresh. With 20 shells open, ICHOR leaves the fallback renderer idle. The median cost of switching manually to SwiftTerm for the first time rises from 2.08 to 5.11 ms.

### Local file search and Git review

The [probe](../scripts/ProjectFileProbe.swift) compiles the local file backend, text codec, Git models and diff parser from each checkout with Swift optimization enabled. It runs outside the GUI. Each binary uses the same 20,958 temporary files in 42 directories and two synthetic patches of just under 2 MiB each. The timer excludes file creation, Git subprocesses and result verification.

After one warmup pair, 12 alternating pairs produced the following medians. The script compares hashes of ordered search output and truncation, plus every patch row’s kind, numbers and text. All outputs matched.

| Operation | Alpha 90 (ms) | Alpha 91 (ms) |
| --- | ---: | ---: |
| Search `needle` (40 matches) | 124.20 | 63.21 |
| Search `missing swift` (no matches) | 119.18 | 59.81 |
| Search `module-16 swift` | 51.56 | 27.64 |
| Search `file` (hit result limit early) | 2.91 | 3.03 |
| Search `normal` (hit result limit early) | 2.97 | 3.13 |
| Parse ASCII patch | 23.23 | 8.19 |
| Parse multilingual patch | 22.62 | 11.21 |

Filtering before sorting saves work on sparse queries. A query that fills the 200-result limit in the first subdirectory can inspect more names before it returns. Both common queries cost slightly more.

### Idle terminals and background output

Two temporary release builds extended the 20-shell fixture. Each observation sampled the desktop process with `proc_pid_rusage` over nine seconds. The first started about 3.15 seconds after all shells became ready. The next started 4.7 seconds after hiding 19 panes. The table reports medians of four runs per build. CPU is a percentage of one core, memory is physical footprint at the end of the interval.

| Panes visible | Alpha 90 CPU | Alpha 91 CPU | Alpha 90 MiB | Alpha 91 MiB |
| ---: | ---: | ---: | ---: |
| 20 | 0.028% | 0.030% | 143.5 | 133.2 |
| 1 | 0.006% | 0.007% | 97.3 | 86.9 |

Median idle CPU use was below 0.04% of one core in both configurations. Memory varied across runs. With all panes visible, Alpha 91 ranged from 74.9 to 133.6 MiB. After the idle samples each hidden shell emitted 2,500 lines and a final marker. Both builds retained all 19 markers and all 20 PTYs in every run.

### Large canvases

Four pairs in Playwright WebKit alternated the launch order and used the same 956 × 672 viewport, a 240 px mounting margin and synthetic text cards. Each timing is the median sum of ten JavaScript updates including forced layout, after a warmup. The measurement excludes the waits between frames. A separate transfer test sends five wheel events per frame for 24 frames and counts UTF-8 JSON payload bytes at a simulated bridge. It excludes WebKit framing and disk writes.

| Cards | Operation | Alpha 90 | Alpha 91 |
| ---: | --- | ---: | ---: |
| 1,000 | Pan (ms) | 8.5 | 6.0 |
| 1,000 | Zoom (ms) | 231.5 | 10.0 |
| 1,000 | Camera payload (bytes) | 2,331,772 | 2,906 |
| 4,096 | Pan (ms) | 34.5 | 23.5 |
| 4,096 | Zoom (ms) | 970.0 | 29.0 |
| 4,096 | Camera payload (bytes) | 9,588,780 | 2,898 |

Moving the camera updates the transform and the visible previews. A pending layout edit still saves the full state. The checks also cover edits followed by pan, reopen, undo, switching boards and closing before the next frame.

### Terminal input

Two instrumented release builds ran a set of six pairs and a second set of twelve pairs at each load. Each pair alternated which build ran first. Each run discarded five warmups and recorded 36 inputs. The table pools both sets using the nearest rank for each percentile. One terminal is visible. The busy cases add 9 or 19 headless holders and continuous output in the foreground. The timer starts at the app input event and ends at presentation of the echoed key. It excludes hardware input latency.

| Terminals | Samples per build | Alpha 90 median / p95 (ms) | Alpha 91 median / p95 (ms) |
| ---: | ---: | ---: | ---: |
| 1 | 648 | 9.97 / 21.83 | 9.82 / 22.34 |
| 10 | 648 | 13.42 / 32.24 | 12.82 / 29.77 |
| 20 | 648 | 13.03 / 33.25 | 12.92 / 31.06 |

Both releases presented all 1,944 measured keys. The one-terminal p95 rose by 0.50 ms. At ten terminals the first set had a slower p95 on Alpha 91, and the larger repeat reversed that ordering. The two sets are included separately in the data. The median changed by less than 0.6 ms at each load. The larger ratios below apply only to parser workloads.

A separate fixed-work check ran one and twenty holders, four times per build. Each shell emitted 12,000 lines. The probe checked the final marker, reconnected to the same child and verified shutdown and socket cleanup.

| Holders | Alpha 90 CPU per holder (ms) | Alpha 91 CPU per holder (ms) | Alpha 90 elapsed (ms) | Alpha 91 elapsed (ms) |
| ---: | ---: | ---: | ---: |
| 1 | 38.18 | 37.83 | 52.80 | 58.25 |
| 20 | 28.51 | 27.53 | 367.85 | 363.40 |

The single-holder elapsed time rose from 52.8 to 58.3 ms while CPU time changed by less than 1 ms. The twenty-holder runs took about 0.36 seconds on both builds. These measurements include scheduling and the fixture shell.

### Concurrent output and reconnects

Each test shell emitted 150,000 lines. We ran 32 holders twice per build in ABBA order. The 64-holder test ran nine times per build on the same shared Mac. An initial BA pair was followed by ABBA BAAB and then BAAB ABBA. Each 64-holder run produced 9.6 million lines. All 1,152 sessions across the 18 large runs delivered a final marker, reattached to the original child, answered a ping and shut down. Half exited at the shell prompt and half received an explicit stop.

| 64 concurrent holders | Alpha 90 | Alpha 91 |
| --- | ---: | ---: |
| Median time to all markers (s) | 12.36 | 12.21 |
| Median CPU per holder (ms) | 344.0 | 350.6 |
| Median peak physical footprint (MiB) | 182.2 | 175.4 |
| Range of sampled peaks (MiB) | 164.1–219.1 | 165.0–358.3 |

Footprint covers the holder processes together during the burst. It excludes the desktop, test reader and child shells. The peak depends on how much output waits for the reader. The peaks varied too much to conclude that Alpha 91 uses less memory under this load.

The load test checks completion and the last screen after a reconnect. A separate [slow reader test](../engine/tests/session.rs) compares each byte of 16,000 numbered lines, including Unicode and ANSI escapes, across arbitrary frame boundaries. It also checks the child’s exit status.

### Parser throughput

The same C driver linked each app’s static ICHOR library. One warmup per build preceded 24 alternating measurements of each input. The synthetic agent case has 100,000 updates. The driver checks the final grid and exposes the input and grid digests in the raw data. The rows below measure parser work only.

| Workload | Alpha 90 median (ms) | Alpha 91 median (ms) | Ratio |
| --- | ---: | ---: | ---: |
| `scroll` | 5.07 | 4.94 | 1.03× |
| `russian` | 12.36 | 12.36 | 1.00× |
| `mixed` | 13.60 | 13.36 | 1.02× |
| `progress` | 7.23 | 6.81 | 1.06× |
| `repaint` | 21.77 | 22.15 | 0.98× |
| `agent` | 21.37 | 20.76 | 1.03× |
| `delete` | 12.98 | 9.57 | 1.36× |
| `insert` | 11.45 | 10.41 | 1.10× |
| `erase` | 6.94 | 6.14 | 1.13× |
| `cldr-10` | 42.63 | 41.58 | 1.03× |
| `cldr-en` | 21.02 | 19.93 | 1.05× |
| `cldr-ru` | 14.75 | 14.51 | 1.02× |
| `cldr-hi` | 51.53 | 50.35 | 1.02× |
| `region` | 275.60 | 21.35 | 12.91× |
| `region-style` | 325.54 | 32.17 | 10.12× |
| `delete-24` | 27.31 | 7.93 | 3.44× |
| `insert-24` | 26.48 | 9.59 | 2.76× |
| `delete-110` | 14.82 | 10.96 | 1.35× |
| `insert-110` | 15.44 | 11.57 | 1.33× |

The largest gain is confined to scrolling inside a fixed terminal region. The agent replay improved by about 3%. Full repaints took about 2% longer. These figures describe the ICHOR libraries in these exact builds. For the effect of compiler changes alone, see [TALOS on a fixed ICHOR revision](https://github.com/Neky777/talos/blob/348d47a7694b47aae5612aa913ea6cbcb1577308/bench/rc3.md).

### Run the comparison

Use trusted local copies of both [release applications](development.md). Keep the display awake and visible. Run the probes one at a time. The standard desktop builds expose the UI checks. Key presentation requires separate [instrumented builds](ichor.md#compare-the-two-apps).

```sh
old="/absolute/path/to/Alpha90.app"
app="$PWD/build/release/NEKYIA.app"
bin="$app/Contents/MacOS/NekyiaDesktop"
python3 scripts/compare-ui.py "$old" "$app" --rounds 4 > build/desktop.json
"$bin" --check-art --measure-overview
"$bin" --check-art --measure-warm
python3 scripts/bench-holders.py "$app/Contents/MacOS/nekyia-session" \
    --counts 1,20 --lines 12000 --idle 1.5 --json build/holders.json
python3 scripts/compare-ichor.py --alpha90-app "/path/to/instrumented/Alpha90.app" \
    --rounds 6 > build/presentation.json
# Repeat using --rounds 12 and a separate output file for the second set.
```

To repeat the stress check, run the holder probe with `--counts 32` and `--counts 64` separately, using `--lines 150000 --idle 3 --timeout 90`. Give each run its own JSON path. To reproduce the byte comparison, run `cargo test --locked --manifest-path engine/Cargo.toml --test session delayed_reader` with the default parser or with the [ICHOR test configuration](development.md#test-a-change).

For the file and canvas comparisons, point `oldSource` at an unmodified Alpha 90 source tree (a historical baseline omitted from this snapshot). Provide Playwright with WebKit. The browser checks use local pages and a simulated bridge.

```sh
oldSource="/absolute/path/to/alpha-90-source"
python3 scripts/compare-files.py "$oldSource" --rounds 12 > build/files.json
node scripts/check-art-camera.cjs "$oldSource"
node scripts/check-art-paint.cjs "$oldSource" --rounds 4
node scripts/check-overview.cjs "$app"
```

The parser check uses two local TALOS archive directories, each with a manifest, header and static library. Use the [TALOS sources and fixture instructions](https://github.com/Neky777/talos/tree/348d47a7694b47aae5612aa913ea6cbcb1577308/bench), the [ICHOR checkout](development.md) and the same input generator for both builds. The script checks previously downloaded fixtures and prints the exact archive hashes. Compare them with the tested builds before interpreting the timings.

```sh
python3 scripts/compare-parsers.py /path/to/alpha90-archive /path/to/alpha91-archive \
    --talos /path/to/talos --ichor /path/to/ichor --runs 24 > build/parsers.json
```

## Alpha 80

The following results compare Alpha 80 (build 142) with Alpha 73. They use an earlier version of the application.

### What changed

Desk switches reuse unchanged rows and top bar controls. Hidden sidebars defer row updates until they reopen. Settings creates sections on demand. Browser navigation updates share a main-loop refresh. File listing and Git review avoid duplicate work when the visible content is unchanged.

A canvas keeps one empty, nonpersistent WebKit view for up to 20 seconds. Only the original project may reuse it after the blank navigation has completed. Content, handlers and interactive frames are detached on close. The page still reloads cards from storage. A first open or a switch to another project still pays for WebKit setup.

Overview can resume for 15 seconds when the project list is unchanged. Leaving it pauses animation, cancels scans, removes watches and disconnects the message handler. A resumed view scans again. Occluding the app drops parked views. The shorter reopen time comes with a temporary memory cost.

### Measurements

Same Mac, same TALOS archive, two optimized builds. [Recorded samples](benchmarks/alpha-80.json) include all UI timings in milliseconds. Each column shows the median of a single fixture run. Both windows were brought to the foreground before the timed work. First open has only one sample per build and includes WebKit setup. In a separate run with inconsistent window focus, the first open took 734 ms on Alpha 73 and 533 ms on Alpha 80. Treat this measurement as highly variable.

| Operation | Samples per build | Alpha 73 | Alpha 80 |
| --- | ---: | ---: | ---: |
| Desk ↔ project, sidebar visible | 20 | 50.13 | 9.42 |
| Desk ↔ project, sidebar hidden | 20 | 49.68 | 8.14 |
| Settings, initial layout | 5 | 78.35 | 35.90 |
| First canvas open | 1 | 283.04 | 252.91 |
| Canvas reopen | 10 | 100.98 | 27.10 |
| Canvas reopen during output | 11 | 101.12 | 24.89 |

The desk timer ends after synchronous AppKit layout with transitions disabled. Settings measures construction and initial layout. The canvas timer ends after delivery of all 50 cards and confirmation that at least one card is mounted in the DOM. These measurements exclude final display presentation. The busy case starts three bounded shell output loops before opening the same board repeatedly. No agent credentials or network calls are required.

In a separate WebKit check with 50 cards, 120 wheel events dispatched in a single turn produced 120 layout messages on Alpha 73 and one on Alpha 80. The test verifies the final camera offset using a simulated native bridge. The regression test in `scripts/check-art-library.cjs` also checks for zero inline style changes on individual cards during a pan. Browser timer resolution and event batching make this unsuitable for reporting frame rate.

### Terminal input under load

The [ICHOR comparison](ichor.md#build-with-talos) used instrumented bundles with one visible Metal surface and synthetic output in the other terminals. Each cell shows median and 95th percentile key-to-presentation latency in milliseconds across 72 inputs. Both builds used ICHOR 0.11. The Alpha 80 instrumented run preceded the final toolbar reuse and inactive-view cleanup.

| Terminals | Alpha 73 | Alpha 80 |
| ---: | ---: | ---: |
| 1 | 16.09 / 31.24 | 14.17 / 24.89 |
| 10 | 10.27 / 27.82 | 10.28 / 19.07 |
| 20 | 10.47 / 27.67 | 10.77 / 23.39 |

All 432 inputs reached presentation. Median latency at 20 terminals rose slightly while the slower tail improved in this run. At 20 terminals the desktop process used 9.94% of one CPU core on Alpha 73 and 10.55% on Alpha 80. Its median peak resident size was about 62 MiB in both cases. These figures cover the terminal fixture only. Repeated paired runs are needed to distinguish small differences from noise. There is no comparison to other products and no steady-state energy estimate.

### Reproduce

Build the [Mac app](development.md) in release mode. Use a visible desktop. Keep the fixture in front for the keyboard and pointer checks. Run each command to completion before starting the next. Inspect the output for `Studio Art checks OK` and `Prism checks OK`.

```sh
app="$PWD/build/release/NEKYIA.app"
bin="$app/Contents/MacOS/NekyiaDesktop"
tmp=$(mktemp -d)
"$bin" --check-art --measure-ui
mkdir -p "$tmp/art" "$tmp/prism"
open -n -W --stdout "$tmp/art.log" --stderr "$tmp/art.err" "$app" --args --check-art "$tmp/art"
grep 'Studio Art checks OK' "$tmp/art.log"
open -n -W --stdout "$tmp/prism.log" --stderr "$tmp/prism.err" "$app" --args --check-prism "$tmp/prism"
grep 'Prism checks OK' "$tmp/prism.log"
node scripts/check-art-library.cjs
```

The timing command uses an isolated example workspace, three temporary PTYs, 50 projects and 50 text cards. It checks focus after closing the canvas and verifies the shell process IDs before printing `NEKYIA_UI_MS`. Navigation discards two warmup transitions per sidebar state. For an Alpha 73 baseline, add [ResponsivenessCheck.swift](../Sources/Desktop/ResponsivenessCheck.swift) and the corresponding argument dispatch in [StudioCheck.swift](../Sources/Desktop/StudioCheck.swift) to a separate checkout of `b638d5c` before building it. Keep the original HTML and all other desktop sources for that checkout.
