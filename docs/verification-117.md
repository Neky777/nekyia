# Alpha 117 verification

[Developer guide](README.md) / Build 179 · Apple silicon

These results describe the original Alpha 117 build, before the source release changes. That build uses the same ICHOR 0.13 library as build 178. This pass covers common failures when switching between live CLI sessions, setting up a project and checking the work of a team. Use the [build instructions](development.md) and [performance measurements](performance.md) to repeat it.

## Reproduction checklist

| Workflow | Action and expected result | Evidence |
| --- | --- | --- |
| Terminal | Change panes, open search, open Settings or a sheet, then close it. The selected terminal regains focus. While another window owns focus its shortcuts cannot switch terminals. | AppKit navigation checks and [focus tests](../Tests/DesktopTests/TerminalFocusTests.swift) |
| Fresh project | Open an empty folder, a repository with no commits and a repository without a GitHub origin. Check the error before starting a worker. Fix the condition and check again. | [Bridge fixtures](../engine/tests/team.rs) and a disposable checkout on Linux |
| Server project | Switch devices, edit the folder, enable private creation explicitly, lose the reply and switch back. Repeating the action must never send a second create request. After a confirmed creation and a failed clone, offer a clone of the same repository. | English and Russian project flows, [server tests](../engine/src/remote/projects.rs), real Git clone and a simulated creation response |
| Team | Edit a roster, switch to Swarm and back, press Escape and keep editing. The pending change must remain unapplied. Discard explicitly. Replace a step with a pending note and check that recovery preserves the old text without attaching it to a different step. | [AppKit flows](../Sources/Desktop/PrismFlowPreview.swift) and [draft tests](../Tests/DesktopTests/TeamDraftTests.swift) |
| Git and review | Stage only part of a change. Check the diff after an index update. Approve a specific PR revision and advance its head. The previous approval must not authorize a merge. | [Index tests](../Tests/DesktopTests/GitReviewIndexTests.swift) and local Git fixtures with simulated GitHub responses |
| Setup | Change devices, check setup targets, and verify that a Cursor link to Grok is skipped. Install a skill using the default managed targets. | Seven installed CLI flag checks, synthetic launch contracts, two live public skill downloads in temporary directories |
| Canvas | Edit a version, try switching, then press Escape or select another destination. Keep the draft until the same action is confirmed. | [WebKit check](../scripts/check-art-library.cjs) with three versions and [AppKit check](../Sources/Desktop/ArtCheck.swift) with two |
| Mobile | Search inactive and server projects, switch sessions with pending text, delay a send, drop a project acknowledgement and reload. Check the pairing again after 128 accepted requests. | [WebKit fixture](../scripts/check-mobile.cjs) at 390 and 320 CSS pixels and [project tests](../Tests/DesktopTests/MobileProjectsTests.swift) |
| Session recovery | Keep a shell busy through a normal quit and a simulated desktop crash. Verify the same child PID, output and input draft after reopening. Repeat SSH reconnect on Linux. | [Isolated lifecycle check](../scripts/check-lifecycle.sh) and disposable ARM64 Linux VM with OpenSSH |
| Update | Validate a signed update from 178 to 179. Reject replay and a modified file, then restore the previous app in a temporary directory. | [Update verifier](../scripts/check-update.swift) |

## Open issues on build 179

The final packaged run passed 17 of 18 groups. English Prism failed at vacant terminal focus recovery. One separate attempt reached the first sidebar hover assertion and failed there. Another reproduced the focus failure. Russian Prism and the separate session restoration checks passed. The cause is unresolved. Do not treat this build as a beta release or assume automatic focus recovery is reliable.

## Test environment and limits

- Swift ran 14 lab tests and 379 desktop tests. Optional inputs were a TALOS checkout for the graph, public skills for the installer and read-only aggregate usage from one paired station.
- Rust ran 256 tests with ICHOR and 237 with the default features. These configurations cover overlapping cases. Formatting and Clippy with warnings denied also passed.
- The packaged AppKit checks cover nine groups in both languages. Four groups also run in English with reduced motion. WebKit exercises the welcome screen, Overview, Canvas and Mobile. The Figma exporter has three separate Node tests.
- Linux ARM64 and x86-64 helpers were built. The ARM64 VM exercised reconnect, file transfer, localhost forwarding, skill installation, reports and worker visibility. Pi and Codex in the VM were fixtures.
- Mobile used simulated messages in desktop WebKit. Check a physical iPhone, a second clean Mac and provider sign-in on their real accounts before claiming those paths. No provider quota or speed comparison with another application follows from these checks.
- This candidate has a local signature. Developer ID signing and Apple notarization remain separate [distribution steps](alpha.md#signing-for-distribution).
