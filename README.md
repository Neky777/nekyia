![NEKYIA — A home for your agents](docs/media/nekyia.png)

**NEKYIA is a native macOS workspace for command-line coding agents.** Open a project, start an agent in a real terminal and keep working in the same window as it edits files. Ask a second agent to review the patch. You can see each command, take over any terminal and come back to a running session after quitting the app.

**Experimental alpha · source build** · `2.0.0-alpha.117` · Build 179 · macOS 26+ on Apple silicon · Swift, Rust and Blood

The local debug build uses ad hoc signing and has no Apple notarization. macOS may block downloaded builds. Start in a test folder. See [installation and update details](docs/alpha.md#install-an-alpha).

[Build from source](#build-from-source) · [Developer guide](docs/README.md) · [Architecture](docs/architecture.md) · [Performance](docs/performance.md) · [Contributing](CONTRIBUTING.md) · [Changes](CHANGELOG.md) · [MIT license](LICENSE)

![My Desk with terminals from two projects pinned side by side](docs/media/desk.png)

*An illustrated session on My Desk. Pin terminals from different projects without moving their files or changing their working directories.*

## One workspace, several ways to work

- **Run your own CLI.** Start Codex, Claude Code, OpenCode, Pi, Antigravity, Cursor, Devin, Agentastic, [DAIMON](docs/agents.md#daimon) on Mac or a plain zsh shell. Each agent uses its own account and model configuration.
- **[Explore a project](docs/workspace.md#project-graph).** Press ⌥⌘G to trace local imports, task dependencies and agent activity beside the existing orchestrator terminal.
- **Follow the work.** [Overview](docs/workspace.md#catch-up-across-projects) groups active work, requests, blockers and results across projects. Open a report directly from a row. My Desk keeps the terminals you choose within reach. Open a file, inspect a Git diff or run a browser beside them.
- **[Delegate a task](docs/agents.md#choose-a-worker).** Set the team and its shared limit. The lead can choose a specific profile or let NEKYIA pick a free one from an approved list. Hand off an existing checkout, inspect observed changes and [request an independent review](docs/agents.md#check-a-result).
- **[Track work on GitHub](docs/agents.md#follow-orchestration-from-github-mobile).** Follow each task from its issue through a pull request, review and merge. New GitHub teams give each author a separate checkout.
- **[Share a plan](docs/agents.md#share-a-plan).** Review steps and dependencies with the lead. Check a stalled assignment, pick up from a checkpoint or hand it to a different worker.
- **Work as peers.** Open [Team → Swarm](docs/agents.md#swarm) to give several agents one goal in a shared folder. Keep the chat beside your terminals. Reply to a named peer, send guidance to everyone or invite another agent while they work.
- **Keep project decisions.** [Project Knowledge](docs/agents.md#project-knowledge) stores searchable notes and revisions in the checkout. Agents request excerpts when relevant.
- **[Design on the canvas](docs/canvas.md#deliver-an-editable-figma-file).** Review interactive prototypes beside the terminal. Build a layered document with your agents, merge changes and export device sizes and named states as editable Figma frames.
- **[Check in from an iPhone](docs/mobile.md).** Open **Settings → Remote** and pair over Tailscale. Search all local and server projects, follow live terminals and read team reports. Choose whether the phone can write to agents and plans, create new projects on the Mac, or both.
- **Work on a Linux host.** Open [Settings → Servers](docs/remote.md#connect-a-project) to choose a Linux machine on Tailscale or enter an SSH address. Browse its folders and choose an installed agent or shell. Reattach while the remote process is still alive. Paired stations can also provide file editing and Git review.
- **Share instructions.** [Choose skills](docs/agents.md#skills-and-mcp) from a GitHub collection, a local folder or a ZIP. Review the files before installing. Edit the built-in NEKYIA Skill for new sessions.

## Build from source

Use an Apple silicon Mac running macOS 26 or later, the Apple developer tools with Swift 6.2+, Git, Rust with Cargo, Python 3 and Node.js 24 with npm. The default build uses Blood 0.0.25 and the public [ICHOR checkout](docs/ichor.md). Developers can also [build ICHOR with TALOS and compare both apps](docs/ichor.md#build-with-talos). For a SwiftTerm-only development build, skip the ICHOR checkout and set `NEKYIA_SWIFTTERM_ONLY=1` before running the desktop script.

Clone this repository or extract its source archive. Run the following in the project root. If Blood 0.0.25 is outside your `PATH`, set `BLOOD` to its executable path before building. If you already have the pinned ICHOR checkout, set `ICHOR_ROOT` to that directory and skip the first two commands.

```sh
git clone https://github.com/Neky777/ichor.git ../ichor
git -C ../ichor checkout --detach 174973f5ce8290b71b29e5a359758dd524f9f456
swift package resolve
bash scripts/desktop.sh --alpha --debug
open -n build/debug/NEKYIA.app --args --preview-welcome
```

The last command opens the welcome screen in isolation. You can try it without installing an agent. The build script bundles the Rust helpers, assembles resources and signs the local app. [Build options and signing keys](docs/development.md)

**To start a real session**, close the preview and quit any installed copy of this alpha first. Development builds share its workspace settings. Run `open build/debug/NEKYIA.app`, press `⌘O` to open a folder and `⌘T` to start a shell. Run `pwd` to check the directory. Use `⇧⌘T` to choose an agent.

For a [new Linux project](docs/remote.md#create-a-project-on-linux), press **⌘N** and switch **This Mac** to a saved server. Choose **From GitHub** to clone an existing repository. Select a device in **Settings → Agents** to install a CLI or sign in.

Check **Settings → Agents → Agent Access** before starting a CLI. New profiles start in **Ask**. Existing installations may retain **Full Access**. [Permissions vary by agent](docs/agents.md#access-at-launch).

**Local, remote and worker terminals** open in [ICHOR](docs/ichor.md) by default. Use **Settings → Terminal → Terminal Engine** to change the default or **… → Switch to SwiftTerm** to switch one pane. The shell keeps running. When a worker needs attention, a [team lead](docs/agents.md#inspect-a-live-worker) can request only the rows that changed.

Use **⌘F** to search terminal history without leaving ICHOR. A lead can [read a worker’s visible rows and command events](docs/agents.md#read-a-range-and-command-events) on demand, including while the terminal is attached.

## Where to start in the code

| I want to… | Start here |
| --- | --- |
| Change the desktop, shortcuts or pane layout | [AppKit desktop](Sources/Desktop) · [Workspace guide](docs/workspace.md) |
| Follow a keypress from the window to a process | [Terminal integration](Sources/LabTerm) · [Session lifecycle](docs/terminal.md) |
| Add a CLI or change how tasks reach workers | [Agent integration](docs/agents.md) · [Rust helpers](engine/src) |
| Extend the canvas tools | [Canvas protocol and review flow](docs/canvas.md) |
| Build for a Linux host | [SSH and paired stations](docs/remote.md) |
| Test a patch or prepare an update | [Development](docs/development.md) · [Release guide](docs/alpha.md) |

## Project status

This repository tracks the NEKYIA 2.0 alpha. Some source files and compatibility identifiers still use the earlier name **Prism**. ICHOR handles terminal input, replies and display on the Mac. New local and SSH helpers also use its headless core. [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) provides the macOS host view and compatibility mode. A Rust process owns each PTY. See [dependencies and credits](docs/architecture.md#dependencies-and-credits).

[Report an issue or suggest a change](https://github.com/Neky777/nekyia-feedback/issues/new/choose) · [Report a security concern privately](SECURITY.md)

## License

NEKYIA's original code is available under the [MIT License](LICENSE).
You can build, modify and distribute it, including commercially, with the copyright and permission notice intact.
See [third-party notices](THIRD_PARTY.md) for libraries, fonts, icons and the separate ICHOR engine.
