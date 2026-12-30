[Developer guide](README.md) / Architecture

# Architecture

The AppKit process manages the workspace and draws its panes. Each local session has a Rust helper that owns the pseudo-terminal (PTY) and its child. Closing the desktop can therefore leave a command running. A new desktop can find the session by its identity and ask for the screen again.

```mermaid
flowchart TD
    UI["NEKYIA · Swift / AppKit"] --> State["Projects, desks and workspace journal"]
    UI --> View["SessionView + LabTerm"]
    View <-->|"Local socket"| PTY["nekyia-session · Rust"]
    PTY <-->|"PTY"| CLI["CLI agent or shell"]
    UI -->|"SSH"| Linux["Linux session helper"]
    CLI <-->|"MCP when configured"| Team["nekyia-team"]
    Team --> Workers["Worker sessions"]
    CLI -->|"Canvas tools"| Cards["nekyia-canvas"]
    Cards --> Store["Project cards"]
    UI <--> Store
    Cards --> Render["nekyia-render · WebKit"]
```

## Startup and state

[main.swift](../Sources/Desktop/main.swift) chooses the welcome flow or [Host](../Sources/Desktop/Host.swift) before creating the main UI. [Workspace](../Sources/Desktop/Workspace.swift) holds the projects and session references. [WorkspaceJournal](../Sources/Desktop/WorkspaceJournal.swift) handles persisted state and a verified recovery copy.

Treat workspace recovery, reattaching to a live process and resuming a saved CLI conversation as three different operations. Restoring a pane only restores its place in the UI. The session helper can supply a live terminal. The CLI controls which saved conversations it can reopen in a new process.

## Source map

| Area | Responsibility and entry points |
| --- | --- |
| [Desktop](../Sources/Desktop) | [Host](../Sources/Desktop/Host.swift) coordinates the window. [Commands](../Sources/Desktop/Commands.swift) routes actions. [PrismLanguage](../Sources/Desktop/PrismLanguage.swift) selects localized UI. |
| [WorkspaceKit](../Sources/WorkspaceKit) | Shared layout and shell utilities. [DeskGrid](../Sources/Desktop/DeskGrid.swift) and [PaneTree](../Sources/Desktop/PaneTree.swift) apply them in the desktop. |
| [LabTerm](../Sources/LabTerm) | Terminal input, links, motion and rendering integration. [TerminalLab](../Sources/TerminalLab) exercises it in a standalone executable. |
| [Session engine](../engine/src) | [main.rs](../engine/src/main.rs) owns the session loop. [pty.rs](../engine/src/pty.rs) manages the PTY and screen snapshot. [remote.rs](../engine/src/remote.rs) provides the remote path. |
| [Team](../engine/src/bin/team) | [nekyia-team](../engine/src/bin/nekyia-team.rs) exposes orchestration tools. The desktop configures the roster and displays live workers. |
| [Project tools](../Sources/Desktop/DeskToolFrame.swift) | The common pane header wraps the [file browser](../Sources/Desktop/PrismFilesPanel.swift), [editor](../Sources/Desktop/PrismEditorPanel.swift), [Git review](../Sources/Desktop/PrismGitPanel.swift) and [browser](../Sources/Desktop/Browser.swift). |
| [Canvas](canvas.md) | [ArtHub](../Sources/Desktop/ArtHub.swift) and [ArtStore](../Sources/Desktop/ArtStore.swift) connect the desktop to agent-published cards. [ArtScene.js](../Resources/ArtScene.js) defines shared scene behavior. |
| [Resources](../Resources) | App icons, English and Russian strings, board scripts and [Overview](../Resources/Overview) assets. [overview.py](../scripts/overview.py) prepares embedded content at build time. |
| [Build scripts](../scripts) | [desktop.sh](../scripts/desktop.sh) assembles binaries and resources. [alpha-release.sh](../scripts/alpha-release.sh) verifies the complete bundle and packages it. |

## Compatibility boundaries

- Keep session IDs stable across project and desk views. Preserve the parser and writer contract in both languages when changing [session framing](terminal.md#local-wire-format).
- Validate changes to model options in both the desktop roster and the Rust worker launcher. [Agent integration](agents.md) lists the matching files.
- A project can resolve to a local directory, an SSH target or a paired station. Resolve its backend before file or Git operations. An unavailable remote should stay unavailable.
- Names such as `PrismStudio`, `Prism` and `NekyiaTerminalLab` remain in persisted identifiers and build targets. Renaming one may require a migration. The application name in the UI is **NEKYIA**.

## Dependencies and credits

- [ICHOR](ichor.md) parses terminal output in Blood, encodes input and replies, and draws through an embedded Metal view. It links statically. No compiler or separate ICHOR process is needed on the user's Mac.
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 1.99.6 supplies the AppKit host view and compatibility mode. [TerminalSources](../Plugins/TerminalSources) prepares a build-local copy and applies [motion.patch](../Plugins/TerminalSources/motion.patch). The app includes `SwiftTerm-LICENSE.txt`.
- The Rust helpers use the headless ICHOR library for screen recovery and on-demand worker views. The compatibility build uses `vt100` for recovery. Both builds use `libc` for OS interfaces and `serde_json` for structured data. See the [manifest](../engine/Cargo.toml) and [runtime notices](../engine/NOTICES.txt).
- [Agent icons](../Resources/PrismIcons/Agents) include the [LobeHub notice](../Resources/PrismIcons/Agents/LICENSE-LobeHub). The NEKYIA mark and its [terminal rendition](../Resources/Syzygy/Terminal) are in [Syzygy](../Resources/Syzygy).

See the [MIT License](../LICENSE) and [third-party notices](../THIRD_PARTY.md) for license coverage and redistribution details.
