[Developer guide](README.md) / Terminal sessions

# Terminal sessions and recovery

## Follow one session

1. [SessionView](../Sources/Desktop/SessionView.swift) selects the session and its launch context. [SessionSocket](../Sources/Desktop/SessionSocket.swift) tries the session's Unix socket. For a new local session, it binds a listener and passes it to `nekyia-session` on standard input.
2. The [Rust helper](../engine/src/main.rs) launches the child on a [PTY](../engine/src/pty.rs). Input travels to the PTY. Output updates the helper's headless ICHOR screen even when the desktop is disconnected. A compatibility build uses `vt100` for recovery.
3. [SessionChannel](../Sources/Desktop/SessionChannel.swift) reads messages incrementally. The ICHOR mailbox copies each payload directly from the framed receive buffer into a bounded queue. The selected desktop engine handles each packet once. [ICHOR](ichor.md) handles output, input and replies by default for local, remote and worker panes. [LabTerm](../Sources/LabTerm) hosts the view and supplies SwiftTerm for compatibility. The headless copy never writes terminal replies.
4. On attach, the client sends the current size. The helper reports the child PID, serializes a screen snapshot and requests a repaint. A slow or disconnected view can reattach without holding up the child.

A snapshot captures screen state. It cannot reconstruct every byte a program has emitted. For reconnect bugs, compare the process ID, cursor position, window size and visible contents independently.

## Local wire format

The v1 session stream uses one-byte ASCII tags and big-endian numeric fields. Read the Swift and Rust implementations together before changing framing. A single socket read can contain part of a message or several messages.

| Direction | Tag | Payload |
| --- | --- | --- |
| Desktop → helper | `A` | Attach with four 16-bit window-size fields |
| Desktop → helper | `R` | Resize using the same fields |
| Desktop → helper | `I` | 16-bit byte count followed by input bytes |
| Desktop → helper | `X` | Stop the session |
| Helper → desktop | `H` | 32-bit child PID |
| Helper → desktop | `D` | 32-bit byte count followed by terminal output |
| Helper → desktop | `E` | 32-bit exit status |

The desktop rejects data frames above 8 MiB and unexpected messages before the hello. For parser changes, test split headers and payloads, resize during output and a client that stops reading. See [session fixtures](../engine/tests/session.rs).

## Worker control channel

Only the worker guard can request a [worker frame](agents.md#inspect-a-live-worker) through its private socket. The desktop attachment remains independent. The paired guard and holder opt in via `--worker-frames`. In that mode a reserved 16-bit value of 65535 plus a big-endian 64-bit revision requests a frame. The response is a big-endian 32-bit length followed by up to 48 KiB of UTF-8 JSON. A read leaves pending input, paste state and draft protection untouched. Ordinary follow-ups and the original `--worker` channel retain their existing framing.

The extended [request codec](../engine/src/worker_frame.rs) is negotiated only between a new guard and holder. With `NEKYIA_WORKER_COMPACT_FRAMES=1` the compatible holder replies `C` in place of the ordinary `S` ready byte. Extended reads use marker 65534, the 64-bit screen revision, 16-bit start and count, an 8-bit event flag and a 64-bit event sequence. All multi-byte numbers use big-endian order. Start and count both zero select the entire view. An omitted event cursor uses a zero flag and zero sequence. Ordinary reads keep marker 65535. The holder computes a one-byte change mask per visible row and fetches requested dirty rows one at a time from the same revision.

On attach, the [ICHOR checkpoint](../engine/src/ichor_checkpoint.rs) serializes resolved cells, cursor and supported modes. It skips titles, clipboard requests, links and terminal queries. A checkpoint that cannot fit in the 8 MiB output queue retries without history. If the visible screens still cannot be encoded the holder sends a reset and requests a repaint.

## Reproduce a reconnect

Use a disposable zsh session in a local test folder. Run `echo $$` and `stty size`. Quit with **Quit and Keep Sessions Running**, reopen the same bundle and select the session. Check the PID again. Drag a split and run `stty size` once more. Finish with **Stop Process…** when you are done with the test.

A fresh process resuming saved CLI history will have a different PID. A machine restart or a terminated helper ends the live PTY. Remote survival also depends on [the host](remote.md).

## Terminal Lab

The separate [lab](../Sources/TerminalLab) lets you work on rendering without running the desktop workspace.

```sh
swift package resolve
bash scripts/build.sh
open "build/NEKYIA Terminal Lab.app"
```

Use [suite.sh](../scripts/suite.sh) for deliberate GUI measurements. Record the Mac model, display refresh rate, build type and workload with the result.
