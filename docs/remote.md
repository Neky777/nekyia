[Developer guide](README.md) / Remote work

# Linux sessions and paired stations

Choose the connection type before testing a feature. The remote terminal and the remote file editor have different requirements.

| Feature | Built-in SSH project | Paired station |
| --- | --- | --- |
| Terminal | Linux session helper over OpenSSH | Station connection |
| Session recovery | Reconnect while the helper and child are alive | Managed by the station |
| Files, editor and Git Diff | Unavailable through the desktop file backend | Available with a compatible workspace module |
| Skills, MCP, project notes, inbox and Swarm | Project host | Same host via verified SSH |
| Required artifacts | Linux builds of `nekyia-session` and `nekyia-team` | Separate station client and matching server module |

## Build the SSH helpers

This is optional for a local-only app. On the build Mac, provide the Rust standard libraries for both Linux musl targets. If you manage Rust with rustup, the commands are as follows.

```sh
rustup target add aarch64-unknown-linux-musl x86_64-unknown-linux-musl
rustup component add llvm-tools
bash scripts/linux.sh
bash scripts/desktop.sh --alpha --debug
```

[linux.sh](../scripts/linux.sh) uses the host toolchain's `rust-lld`. The standard build links the pinned [ICHOR core](ichor.md) for each target. Blood needs `llvm-ar` on PATH or in Rust's llvm-tools component. Use the same `ICHOR_ROOT` for Linux and macOS. Set `NEKYIA_SWIFTTERM_ONLY=1` on both build commands for a compatibility bundle. Set `NEKYIA_LINUX_SYSROOT` if the target libraries are supplied through a separate sysroot. The script writes both helpers and `SHA256SUMS` into each of `build/Linux/aarch64` and `build/Linux/x86_64`. The desktop build checks both sets before bundling them.

The app selects a directory derived from the contents of both Linux helpers and the Pi adapter. New builds can coexist with an active helper. Staging a directory starts no service. Existing sessions keep the process that owns their PTY. The desktop engine preference affects the Mac view independently of the Linux binary.

Alpha 35 was exercised on Linux x86-64 with a disposable PTY and a fixture CLI. Checks covered reattachment to the same PID, recovery text, Unicode and concealed cells, clipped row deltas while attached and cleanup. A [terminal wait](agents.md#wait-for-a-terminal-event) woke on a command ending and the event window preserved both OSC 133 exit codes between reads. A group wait returned the first exit without a screen payload. The same fixture paged through a report and resumed a saved plan. The temporary project was removed after testing. The ARM64 artifact was cross-built only.

Alpha 40 was checked on Linux x86-64 with the packaged session helper, the team bridge and two disposable PTY workers running a fixture CLI. The check used the framed project channel to verify the tool catalog, shared plan, stale edit rejection and checkpoint links. It also exercised help and quota signals, an explicit [handoff](agents.md#recover-and-hand-off-an-assignment), duplicate rejection and cleanup. No provider account was used. The ARM64 binaries were cross-built only.

Alpha 45 was checked on Linux x86-64 using the packaged helpers in a versioned user directory. Two temporary PTY jobs exercised profile selection, declared paths, delivery and repeated acknowledgement, a reported quota blocker, recovery and a handoff with explicit context. The fixture used no provider account and removed its temporary state. The Linux ARM64 binaries were cross-built only.

Alpha 50 was checked on Linux x86-64 using three temporary PTY assignments and the packaged helpers. A fixture CLI reported a file change and checks, handed off the shared checkout, requested a revision through a separate reviewer and applied the lead’s instruction. A second correction tied to the outdated review was rejected. Temporary jobs and their files were removed. No model provider was involved. ARM64 was cross-built only. Separate local tests covered handoff of an isolated worktree with tracked and untracked edits.

Start a new remote lead and worker for [automatic selection](agents.md#choose-a-worker), [result receipts](agents.md#project-inbox), [multi-worker waits](agents.md#wait-across-workers), checkpoints and paged reports. Old sessions stay attached to their original helpers. If the pair lacks support, use ordinary report delivery and the read tools it advertises.

Alpha 95 was exercised on a disposable Alpine Linux ARM64 guest. Checks covered key login, reuse of a private connection, installation in an owner-only directory with inherited setgid, browsing a path with spaces and Cyrillic characters, and rejection of a group-readable install directory. The packaged app reattached the shell with the same PID, screen and pending input, transferred files, downloaded images without overwriting a prior copy, and opened a guest loopback page in WebKit. The x86-64 helpers were cross-built. Prompt parsing was tested with synthetic challenges. The live guest used a known host key and a test identity.

## Create a project on Linux

For an existing repository, select the server in **New Project → From GitHub**. Git runs on the host and uses its own HTTPS credentials. If the connection drops, check the destination before trying again. Use **Settings → Agents** on that same host to install or sign in to a CLI.

For a new folder or private repository, follow these steps.

1. Press **⌘N** and change **This Mac** to **Server AI** or a saved SSH host. The picker appears when a paired profile or a saved server is available. To add a host, use **Settings → Servers**.
2. Enter a name and choose the parent folder. The initial location is the remote account’s home. Check the full destination below the folder picker.
3. Choose an installed agent or **Server Shell** under **Start With**. If you refresh, NEKYIA keeps that choice when the agent is still installed.
4. Leave **Private repository on GitHub** off to create an owner-only folder. To start with a published default branch, turn it on. The option requires Git and GitHub CLI on that server. Sign in to the intended account there with `gh auth login`. Switching devices resets the option.
5. Click **Create** to open a standard SSH project. A paired station keeps its own terminal.

For a private repository, the Linux helper checks the server account, creates the repository with an initial commit and checks out the default branch into a new folder. The Mac does not forward GitHub credentials. If GitHub confirms creation but the checkout fails, the form switches to **From GitHub** and fills in the repository. Retry the checkout there. If confirmation is missing, check both GitHub and the folder before deciding what to do next. While the form stays open, switching hosts or attempting another project keeps earlier unconfirmed destinations protected from duplicate creation.

If the folder already exists or SSH disconnects before confirmation, use **Open Folder…** on the selected server to check it. NEKYIA does not repeat an unconfirmed creation. Use **Refresh** to check availability after installing a CLI. If SSH requires a new login, connect through **Settings → Servers** first.

Helper transfers use SSH compression on dedicated upload connections. The reply budget grows with file size up to four minutes. Ordinary terminal connections and port forwards keep their existing settings.

## Connect a project

1. Select **Settings → Servers → Add Server**, the device at the foot of the sidebar, or **File → Connect to Linux…**.
2. Select an online Linux machine or choose **Enter SSH Address…**. The manual form accepts a hostname, an IPv4 address, `user@host` or a host alias from `~/.ssh/config`. Use an alias for custom ports, jump hosts, identity files or IPv6.
3. With Tailscale, enter the Linux username if it differs from the SSH default. The optional name labels this connection on this Mac. Choosing a device still requires SSH access.
4. Choose **Connect**. Verify a new host’s SHA-256 fingerprint with the server owner before trusting it. The packaged [prompt helper](../scripts/server-askpass.swift) supports host confirmation, a password or a key passphrase. A changed host key blocks connection. Keyboard-interactive challenges are unsupported. If Tailscale SSH asks for a login check, follow the displayed Tailscale link.
5. Browse the home directory or enter an absolute path. Use **Open Project**, then select the server shell or an available agent. The server needs a writable home, `sha256sum`, a readable checkout and `uname -sm` reporting `Linux x86_64` or `Linux aarch64`. Set up the agent CLIs and their accounts on Linux.
6. To verify recovery in a disposable shell, run `hostname`, `pwd` and `echo $$`. Reconnect and compare process IDs. Stop the test session when finished.

### What the Mac remembers

[Discovery](../Sources/Desktop/TailnetDiscovery.swift) runs the local Tailscale CLI with `status --json` when the picker opens or you refresh it. It lists Linux peers with Tailscale IPv4 addresses, including a Linux exit node. Offline entries are disabled. It needs no API token, sends no SSH probes to listed peers and makes no changes to Tailscale. The manual form works without the CLI.

[Connect](../Sources/Desktop/ServerLogin.swift) starts a private OpenSSH connection. NEKYIA installs versioned, verified helpers under `~/.nekyia-preview/` on the selected host. [Folder listing](../engine/src/remote/folders.rs) reads directory names without creating a session. It skips symlink entries, caps scanning at 8,192 entries and returns up to 512 names or 64 KiB. Type a path directly to reach a folder outside that list.

The Mac saves the SSH destination and display name after a successful listing, then the last opened path. Use **…** to rename or forget a saved shortcut. Existing projects, processes and OpenSSH records are independent of these shortcuts. The paired Server AI profile remains separate.

NEKYIA never saves passwords or passphrases. The private SSH connection can be reused for up to ten idle minutes with a one-hour limit on reuse. Automatic reconnect and forwards use strict, non-interactive SSH. If a password is required again, use **Settings → Servers → Connect**. Set up a key or SSH agent for unattended recovery and port forwarding.

A dropped Mac connection can leave the command running on Linux. Host policies that terminate user processes on logout, a reboot or an explicit stop can end it. Test the actual host before relying on unattended work.

## Agent tools on Server AI

A paired project can use **Settings → Skills & MCP**, **Project Knowledge**, **Agent Feedback** and **Swarm**. The saved station host must match the local profile. OpenSSH still requires a trusted host key and a non-interactive login. Select the device and project before adding a skill. The remote library handles both project and global scopes.

These tools use the same per-build Linux helpers as an SSH project. Their names and content hashes determine the install directory. A changed build installs alongside the old one. No running station service is replaced. Each swarm starts on its project host and uses the CLIs found there. The current agent access choice and project guide travel with new launches. Existing terminals retain their original instructions and tools.

To use a new lead alongside an older paired session, right-click the project and select **Open as SSH Project**. This opens or reuses a separate SSH project pointing at the same folder. Check the location and agent choice before starting. Both projects see the same files and project notes. Each project ID has its own inbox, task history, team and swarm. Coordinate writes to common files.

After Mac sleep the desktop attempts to reattach visible remote terminals, workers and task reports at approximately 2, 7, 19, 43 and 73 seconds. Each connection recovers independently. A second sleep cancels outstanding timers and carries pending connections into the next wake cycle. Leaving a pane or project removes it from automatic retries. Wake recovery only attaches to existing sessions. Use **Reconnect Terminals** when the connection returns later.

On a disconnected pane, **Reconnect** and the circular arrow request the original session. For plain SSH projects, **Start If Session Ended** also permits a new process when the old one is gone. Paired sessions remain attach-only. **Reconnect Terminals** drops stale worker connections for that project. Visible workers reattach immediately and workers hidden by zoom reattach when revealed.

## Paired workspace tools

A paired station needs a matching `prism-workspace` module. [Staging the client](alpha.md#stage-the-station-client) is a build step and does not install anything on the server.

With a compatible link, use **Open on Desk → Files and Editor** or **Git Diff** on the station project. Double-click an existing text file to edit it. The station editor supports files up to 2 MiB. If a newer revision exists, reload it or explicitly confirm the overwrite. After a disconnect, keep the editor open until the save result is known.

Git review is read-only. Refresh the station panel manually to see new changes. The editor excludes symlinks and Git internals.

## Where to investigate

- **Connection fails before launch** — check [OpenSSH arguments and platform checks](../Sources/Desktop/RemoteSSH.swift), then [the Rust remote handler](../engine/src/remote.rs).
- **Terminal works but files are missing** — check [StationLink](../Sources/Desktop/StationLink.swift), [StationWorkspace](../Sources/Desktop/StationWorkspace.swift) and [backend selection](../Sources/Desktop/PrismFilesBackend.swift). A missing remote backend must never resolve to a local checkout.
- **Usage is missing** — [StationUsage](../Sources/Desktop/StationUsage.swift) has its own data path. A working terminal alone does not confirm that the station can return counters.

Use test hosts you control. Keep real hostnames, usernames, absolute project paths and connection credentials out of fixtures and reports.
