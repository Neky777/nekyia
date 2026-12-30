# Changelog

User-visible changes in the NEKYIA 2.0 alpha. [Build from source](docs/development.md) · [Update an installation](docs/alpha.md)

## Unreleased

- Prepare the NEKYIA 2.0 source for release under the [MIT License](LICENSE). Include license notices in desktop builds and use locally drawn initials for Agentastic and Devin.

## 2.0.0-alpha.117 · Build 179

- After installing an agent, choose **Set Up** on the same device or **Check Again** to repeat detection without reinstalling. Cursor discovery and sign-in skip aliases that resolve to Grok.
- **Skills & MCP** uses the same list of supported clients as the installer. Installing with the default selection works even when DAIMON is available as a worker.
- Create a private GitHub repository on a Linux server, clone an existing one or start with a folder. If GitHub confirms creation but the clone fails, the form offers to clone the existing repository. Project fields keep their labels. Refresh preserves any available agent selection. The form remembers multiple unconfirmed destinations and blocks duplicate requests.
- Team checks the checkout, initial commit and GitHub origin before launching isolated work. Fix a configuration error without losing roster edits or using a worker slot. GitHub always gets separate branches. Turning publishing off restores the local worktree choice. New leads use bridge 117.
- Team keeps pending changes when switching to Swarm. Closing the editor or quitting asks before discarding roster edits and plan notes. Recover notes from replaced steps in **Plan → Unsent Notes**.
- Overview reflects decisions on the current pull request revision. Merged work leaves the attention queue. Review includes staged and unstaged changes. The project graph refreshes when the plan changes.
- Use `⌘K` and type `> install` to open agent settings. Terminal shortcuts respect search, settings and sheets. A click returns input to the terminal. Shifted menu commands work separately from their unshifted counterparts.
- Browser history follows the selected tab across loopback connections. Canvas asks for separate confirmation when you change versions or leave with unsaved edits. Hidden groups survive layout changes.
- Linux helper uploads use compression and a bounded, size-based timeout. Mobile keeps duplicate protection throughout a pairing even after 128 accepted project requests.

## 2.0.0-alpha.116 · Build 178

- See sign-in, setup and permission prompts in Overview and Tasks. Background alerts open the corresponding live terminal. Five minutes without a visible change prompts an inspection and leaves the worker running.
- Overview highlights failed checks, reviews needing a decision and GitHub pull requests ready for review.
- An automatically selected worker that reports a first-turn usage limit can hand over once during a decision wait. The next eligible harness continues in the same checkout. An unsent draft blocks the transfer. An unpublished GitHub task keeps its issue number and branch. See [handoff conditions](docs/agents.md#automatic-handoff-on-a-reported-limit).
- New teams use bridge 116. Running sessions keep their existing bridge until the next safe restart.

## 2.0.0-alpha.115 · Build 177

- Open experimental Mac testing for Apple silicon with macOS 26 or later. The disk image contains a locally signed app without Apple notarization. macOS may block the first launch.
- Choose **NEKYIA → Send Feedback…** to open the public bug and suggestion forms. Nothing is uploaded automatically. Use [private reporting](https://github.com/Neky777/nekyia-feedback/security/advisories/new) for security issues.
- Recognize installed Agentastic and Devin CLIs at first launch, including Macs with no Homebrew or other agents. A terminal is available without installing anything.

## 2.0.0-alpha.114 · Build 176

- Open Graph, Canvas, Browser and Team from labeled controls. Narrow windows group them under Tools. Team opens the active project’s editor even from the overflow menu. Arrange appears for split layouts.
- Use the sidebar gear or ⌘, to open Settings. Personalization now includes the workspace theme, agent icons, motion, dividers, inactive panes and canvas backgrounds. Overview follows the theme and stops drawing the animated masthead.
- Search Skills by name or agent. A single row lists the agents that have a given external skill, with access to each folder and its instructions.
- Detect Agentastic in `~/.agentastic/bin` on the Mac and Linux. Verify that the selected device can find a newly installed CLI before reporting success.
- Restore input to the last visible terminal when keyboard focus is vacant. Clicking a pane also restores input after switching windows.
- Allow simultaneous team inbox writes to wait up to one second for a busy disk. Other project locks still fail immediately.

## 2.0.0-alpha.113 · Build 175

- Use a single inset terminal surface with straight internal dividers. A 6 pt star marks four-way intersections. The original drag targets remain available.
- Open **Appearance** from the sidebar gear. Switch themes, tune divider contrast and dimming, show agent colors and split titles, or reduce motion without restarting sessions.
- Reach older projects through **More** and tools through **…** or ⌘K. The header follows session activity and offers Git review with branch and tracked change totals on local repositories.
- Match the Metal background of blank terminal cells to the selected theme while preserving explicit CLI colors.

## 2.0.0-alpha.112 · Build 174

- Open Project Graph directly from My Desk with the toolbar button or ⌥⌘G. The shortcut works with English and Russian keyboard layouts. Press it again to return to the same pane.
- Choose a project from Overview or an empty desk with the same shortcut.

## 2.0.0-alpha.111 · Build 173

- Open **View → Project Graph** with ⌥⌘G. Explore local modules and imports, search symbols, preview code and Git history, and pass selected paths into an unsent prompt.
- Switch between Architecture, Tasks and Agents beside the existing lead terminal. Follow observed activity without additional model calls.
- The first eligible agent leads by default with the project’s existing access policy. Keep or change the lead even when the last worker is removed. Swarm remains peer-to-peer.
- Read Git status and history reliably when several local checks finish at once. The Git runner drains standard output and errors while the child runs.

## 2.0.0-alpha.110 · Build 172

- Open an existing repository with **New Project → From GitHub** on the Mac or a Linux server. New private repositories start with a published default branch.
- Install and set up individual agents on the selected device under **Settings → Agents**. Choose the browser for terminal links separately for localhost and external websites.
- Use any of the nine local agents to lead a team. New orchestration rosters default to GitHub issues, isolated task branches and pull requests. Older rosters keep their publication setting. Reviewers and leads can approve and merge a specific head subject to GitHub checks.
- Wait locally for decisions across lead types. Respect reported cooldowns and preserve interrupted assignments for explicit recovery.

## 2.0.0-alpha.109 · Build 171

- Choose **This Mac**, a paired **Server AI** or a saved Linux host in **New Project**. Browse the remote parent folder, preview the path and start with an available CLI or the server shell.
- Select a device in **Settings → Agents** to check or refresh installed CLIs without starting a model session.
- Create one private folder over SSH. Existing paths are preserved. If confirmation is lost, check the folder before trying again. The paired terminal stays attached.
- Add two requests to the Linux helper. Running holders and the Alpha 106 team catalog stay unchanged.

## 2.0.0-alpha.108 · Build 170

- Launch [DAIMON](docs/agents.md#daimon) from the local agent menu. Use `/login` to sign in with ChatGPT and `/new` to start another conversation.
- Resume the exact saved chat for a terminal. Ask and Workspace launch DAIMON read-only. Full Access allows commands and edits.
- Keep the Alpha 106 team catalog, SSH helper protocol and ICHOR 0.13 unchanged.

## 2.0.0-alpha.107 · Build 169

- [ICHOR 0.13](docs/ichor.md#terminal-updates-in-013) speeds up progress-line updates, short ANSI commands and height changes with a full-screen program open.
- Build against Blood 0.0.25 and support the verified TALOS 0.5.0 library on Apple silicon. Linux helpers use the same ICHOR sources with Blood.
- Keep the Alpha 106 team catalog and existing session protocol. Running sessions retain their original holders.

## 2.0.0-alpha.106 · Build 168

- **[Agentastic](docs/agents.md#agentastic)** runs in a dedicated terminal, as a worker or in Swarm. New sessions default to Particle-1 Free with Max reasoning. Workers report each completed turn automatically.
- **Agents** now shows both the Agentastic ghost and the missing Devin logo.

## 2.0.0-alpha.105 · Build 167

- **[Devin](docs/agents.md#devin)** can run alone or join a team or Swarm. New Devin workers default to SWE-2.1 Max.
- **Coordinate Only** can [wait locally](docs/agents.md#wait-for-a-decision) for several workers and receive short reports. Usage can group by role and model.
- **[Swarm](docs/agents.md#swarm)** links chat authors to their live terminals. Headers show peer names and activity. Local OpenCode v2 sessions can show tool counts.
- Removing the last worker now offers to disable an existing team. Adding a replacement cancels the pending disable.

## 2.0.0-alpha.104 · Build 166

- **[Local signing](docs/alpha.md#stable-signing-on-one-mac).** A private build can reuse a keychain identity across desktop updates to reduce repeated folder prompts. The packager checks the app and every Mac helper against the selected certificate.
- Existing terminals keep running with their original helper until restarted. Access to Documents still requires the user's approval in macOS.

## 2.0.0-alpha.103 · Build 165

- **[Swarm Chat](docs/agents.md#swarm).** Starting a swarm opens a resizable chat beside the project terminals. Collapse it to see a count of unread peer messages. The chat stays with its project. Orchestration keeps its existing interface.
- **Named peers.** Each peer gets a distinct English first name for the run. The same name appears across rounds and in reports, including when several peers share a profile.
- **Replies and mentions.** Quote a message or type `@` to pick a recipient. Addressed messages stay visible in the feed and go only to that peer’s inbox. A stale run or an expired reply cannot silently turn into a broadcast.

## 2.0.0-alpha.102 · Build 164

- **[Team → Swarm](docs/agents.md#swarm).** Switch between orchestration and a group of equal peers. Return to Team with your draft intact. The project menu still opens Swarm directly.
- **Live activity.** Read messages and round reports, send guidance to this run or confirm an extra peer using an existing profile. The saved roster and permissions stay unchanged.
- **Longer runs.** Allow up to eight rounds and three hours. Peers that finish early can wait for the next round beyond the normal idle timeout. New runs default to two rounds and 15 minutes.
- **Simultaneous updates.** The inbox briefly retries competing writes. Status checks reopen a snapshot if the coordinator replaces it just as the panel reads it.

## 2.0.0-alpha.101 · Build 163

- **[Settings → Remote](docs/mobile.md).** Pair one iPhone with the workspace over Tailscale. File → NEKYIA Mobile opens the same page. Message and plan editing and project creation have separate permissions. Both start off.
- **All projects.** Search the Mac sidebar by project or host, including server projects and folders without live terminals. Switch projects without pairing again. Drafts stay with their terminal.
- **New Project on iPhone.** Give the folder a name and choose the first agent. The Mac creates a local project under the directory shown in Remote and starts its terminal in the background. Existing folders are never reused.

## 2.0.0-alpha.100 · Build 162

- **[NEKYIA Mobile](docs/mobile.md).** Open File → NEKYIA Mobile on a Mac. Choose a project and pair one browser using a short-lived QR link or eight-digit code over private Tailscale HTTPS. Access starts in view-only mode.
- **Terminals.** Follow live text from already-open panes without changing the Mac’s terminal dimensions, scroll position or controller. With writing enabled, send one line to a recognized, idle agent. A changed screen, busy agent or local draft blocks submission.
- **Team and plan.** Read recent worker reports and see the shared plan. Optional edits use the same revision checks and dependency rules as the Mac.
- **Notifications.** An installed iPhone web app can opt into generic Web Push alerts for the current share. Stop sharing from either device. Access expires after 12 hours or when the desktop quits.

The desktop still ships ICHOR 0.12 and the Alpha 50 agent catalog. No station migration is needed.

## 2.0.0-alpha.95 · Build 157

- **Servers.** Add a Linux host from Settings, File or the sidebar. Choose an online Tailscale device or type an SSH address. Rename or forget shortcuts independently of running projects and paired stations.
- **Sign-in.** Confirm the host fingerprint, use a key, enter a password or follow a Tailscale SSH verification link during explicit connection. Background reconnects stay non-interactive.
- **Remote projects.** Browse Linux directories and open a folder with an installed agent or shell. Reopen the last folder from a saved server. A final attach attempt about 73 seconds after wake gives slow VPN routes more time to return.
- **Trackpad.** Small initial movements on a trackpad can precede the third finger. Both tiled terminals and the desk now wait for the movement threshold before committing to text selection.

## 2.0.0-alpha.91 · Build 153

- **Desk and Settings.** Switching projects keeps unchanged controls and terminal tools in place. Settings builds sections as you visit them. Usage computes date bounds once per report. Recent team reports load the newest entries first.
- **Files.** The editor uses its line index to locate the cursor in long documents. Quick Open reuses search labels between keystrokes. File search filters entries before sorting when the full directory fits the scan limit. Git review decodes large patches one line at a time.
- **Overview.** Read canvas summaries and encode updates away from the main thread. Refresh changed projects, keep focus on unchanged controls and discard pending results from the previous workspace.
- **Canvas.** Panning and zooming save just the camera position. Moving cards and editing groups still save the complete layout. Zooming a large board updates the transform without restyling every card.
- **Terminal.** ICHOR 0.12 reuses rows in scrolling regions and skips redundant draws. Deleting part of a double-width character preserves the following text. Hidden panes defer starting the fallback renderer. Scroll through a finished session to activate it. Live resize keeps the terminal grid in sync. Background status checks wait for the latest output to finish parsing.
- **Agents.** Skip local Cursor links that now point to Grok. Restore the built-in guide within the 4,096-byte limit and preserve custom text. Release the team change lock when the operation completes, even when a child process has inherited the descriptor.

The Mac build supports the [TALOS 0.4.0-rc3 archive](docs/ichor.md#build-with-talos). The worker catalog and session protocol are unchanged. Existing sessions keep running. See [measurements and reproduction steps](docs/performance.md).

## 2.0.0-alpha.90 · Build 152

- **87 · First project.** Open a folder straight from Welcome. Choose an installed agent or start a shell if none is installed. Canceling the folder picker keeps your name and language on screen without saving them. Keyboard focus returns after an install attempt.
- **88 · Settings.** Move between sections with the arrow keys. Keyboard focus is visible on switches and the sidebar. Fixed overlapping controls in Terminal, Agents and Skills & MCP.
- **89 · Work in progress.** A delayed save to a station keeps newer edits in the editor. Each pane has its own undo history. Reconnect attaches to an existing remote session. Git watches and automatic Swarm status checks pause while hidden.
- **90 · Updates.** Check whether the app can be updated before selecting a file. Slow verification shows a cancelable sheet. Diagnostics now include update access, the default renderer, recovery mode and the worker catalog version. A local [distribution check](docs/alpha.md#signing-for-distribution) reports missing release prerequisites before a build.

This desktop release keeps ICHOR 0.11, the TALOS 0.4.0-rc1 archive, the worker catalog and the session protocol. No station update is needed.

## 2.0.0-alpha.86 · Build 148

- **Horizon.** The disk image opens with a Retina background, NEKYIA and an Applications shortcut. The [quick start](docs/Alpha-Readme.txt) stays in the repository.
- The packaging check remounts the finished image, checks the layout and verifies the app signature. The desktop code, terminal engine and station modules are unchanged.

## 2.0.0-alpha.85 · Build 147

- **81 · First launch.** Start with a shell when no CLI is installed. Cancel an agent setup in progress or retry a failed install. If GitHub CLI is missing, the new project sheet explains how to continue locally.
- **82 · Overview.** Create a project or open a folder directly from an empty workspace. Keep the greeting clear of the galaxy at narrow widths, preserve keyboard focus on refresh and announce search and filter results.
- **83 · Team.** See who owns a step and which prerequisite is still open. Prioritize requests, keep your place in a report and handle missing tasks without selecting a different worker.
- **84 · Wake and memory.** Recover visible remote terminals, workers and report connections independently after sleep. Discard cached thumbnails and parked web views under memory pressure.
- **85 · Updates.** Use one version for the app, installer and instructions. Verify the packaged Overview and Welcome pages, include ICHOR attribution and test updating from the previous app with a rollback.

This desktop update keeps ICHOR 0.11, the TALOS 0.4.0-rc1 archive, the worker catalog and the session protocol. No station update is needed.

## 2.0.0-alpha.80 · Build 142

- **74 · Measurement.** Run the [desktop timing fixture](docs/performance.md) with 50 projects, 50 canvas cards and three temporary terminals.
- **75 · Desks.** Keep unchanged sidebar rows and toolbar controls when switching projects. Skip rebuilding the sidebar while it is hidden.
- **76 · Canvas.** Prepare the page template once per language. Reuse a cleared WebKit view for the same project for up to 20 seconds after closing the board.
- **77 · Gestures.** Combine camera and drag updates within a frame. Preserve the final position and avoid rewriting unchanged card styles.
- **78 · Panels.** Build settings sections when selected. Reduce duplicate browser updates, file list work and Git review redraws.
- **79 · Background work.** Pause the Overview animation, detach its message handler and cancel outstanding scans and file watches when leaving. Resume eligible views for up to 15 seconds.
- **80 · Load checks.** Check canvas focus and project isolation. Compare terminal presentation times with 1, 10 and 20 sessions. [See the measurements and limitations](docs/performance.md).

The desktop update keeps ICHOR 0.11, the same compiler and the existing session protocol. No station update is needed.

## 2.0.0-alpha.73 · Build 135

- **69 · Input timing.** The optional benchmark follows a key through PTY echo, drawable acquisition, Metal submission, GPU completion and presentation. [Compare the releases](docs/ichor.md#alpha-73-measurements) with the same TALOS archive.
- **70 · ICHOR 0.11.** Prioritize the first visible response to typing. Restore synchronized presentation for scrolling and ordinary output. The tradeoff during active typing is less even frame spacing.
- **71 · Terminal output.** Limit a single main-thread feed to 64 KiB. Visible terminals get immediate delivery while hidden panes group small packets for up to 24 ms. Changing renderers and revealing a pane flush queued bytes.
- **72 · Background work.** Skip plan polling in a fully covered window and refresh when it returns. When all local interactive workers are idle, check for silent guard exits every four seconds. Report notifications and the check on use stay active.
- **73 · Scrollback.** Accumulate signed trackpad motion against the grid height. Keep history and selections in view across height changes when the rows still exist.

Existing Mac holders and Linux stations need no restart. This release keeps the same Blood implementation and C interface. It includes no changes to the TALOS compiler.

## 2.0.0-alpha.68 · Build 130

- **ICHOR on Mac.** Build the desktop and local session helper with the same verified TALOS 0.4.0-rc1 archive. Blood 0.0.23 remains the default compiler. Check **About NEKYIA** or the support report to identify the build.
- **Performance.** [Compare two instrumented apps](docs/ichor.md#build-with-talos) on the same display with 1, 10 and 20 terminals. The tool times synthetic keystrokes, verifies background output and reports CPU and memory use.

Running terminals keep their current processes. This update requires no change on a Linux station.

## 2.0.0-alpha.67 · Build 129

- **61 · Figma exchange.** A [Phase Shift fixture](tools/canvas-fig/phase-shift.mjs) exercises the handoff from Canvas to Figma. The exporter reopens each generated file and checks the layer tree before returning it.
- **62 · Documents.** Choose **New → Figma document**. Keep text, paths, shapes and images in nested frames. Use rows and columns for Auto Layout or position children freely. Alpha masks, clipping and group opacity travel with the layers.
- **63 · Components.** Reuse component instances and switch color themes. The export includes a Components page for the referenced masters.
- **64 · Variants.** Switch page, width, language and scene state. Check overflow in the editor or ask an agent to check up to six targets in WebKit.
- **65 · Assets.** Inter is available offline for Latin and Cyrillic previews. Documents can carry PNG, JPEG, WebP and font data. Recipients need access to the chosen typefaces in Figma.
- **66 · Collaboration.** Fork by stable layer ID and combine changes from two to eight direct revisions. Conflicting edits identify the affected field and leave the originals intact.
- **67 · Delivery.** Export a saved document to a local .fig file with one editable frame per chosen target. Select the current frame, all states, all widths or all pages. Export requires Node.js 24. Interactive HTML and WebGL remain separate prototypes.

[Canvas guide](docs/canvas.md#deliver-an-editable-figma-file) · The desktop retains ICHOR 0.10 and the Alpha 50 team contract. No station update is needed.

## 2.0.0-alpha.60 · Build 122

- **58 · Workspace.** The desk and project views share a black surface with thin dividers. The active terminal has a small star on its top left corner and a mark beside its sidebar entry. Session activity appears to the right of the name, leaving the agent icon visible.
- **59 · Controls.** Open the focused session’s **…** menu from the top bar. Settings, dialogs, Team, Files, Git, the editor, the browser toolbar and Canvas share typography, spacing and button states. The editor puts the file name, search and save actions in a single header. Swarm and Project Knowledge have menu icons in the bundled catalog.
- **60 · Interaction.** Hold Command to show temporary terminal labels without resizing the terminal or shifting its contents. Use **Settings → Personalization → Terminal Labels → Always** for a dedicated header row. Focus and hover feedback respect Reduce Motion.

The desktop keeps ICHOR 0.10 and the Alpha 50 team contract. Existing agents and stations need no update.

## 2.0.0-alpha.57 · Build 119

- **51 · Returning to work.** Choose an existing Codex conversation or start a new one when a stopped local session has no verified history. Unsaved changes in the design editor, project notes and agent guide get a close check. Reopening the same local folder can recover its canvas after project removal.
- **52 · Workspace.** Return to the focused browser or editor on the desk. Narrow Git panes keep the file path visible. Conflict messages wrap above the editor actions. Team distinguishes loading, disconnected and confirmed empty reports.
- **53 · Boards.** Use **New → New board** to separate directions. Rename, move or pin works from their menu. New deliveries keep the current camera in place.
- **54 · History and trash.** Earlier revisions stay available in version history. Select several works with Shift or Command, move them to Trash and restore them from Works. Removing a secondary board moves its contents to Main.
- **55 · Previews.** Browse static previews. Activate one HTML design on the canvas or run a selected pair in comparison. The editor runs its own preview.
- **56 · Background work.** Scan closed canvases by metadata, reuse unchanged cards and prepare fresh payloads off the main thread. Pause hidden Overview updates, process local report changes through events and skip repeated activity classification for identical terminal footers.
- **57 · Review.** Keep review and reference drafts per card, show new works that need attention and open blocker requests from Overview. The [canvas guide](docs/canvas.md) covers keyboard focus, undo and saved versions.

The desktop retains ICHOR 0.10 and the Alpha 50 team contract. No station deployment or CLI refresh is required for this update.

## 2.0.0-alpha.50 · Build 112

- **46 · Team tools.** Match the launch, contract, tool names and input schemas before asking for a CLI restart. An older version with a compatible catalog can keep working. An Alpha 45 lead needs [one refresh](docs/agents.md#check-a-lead-after-upgrading) to use the new options.
- **47 · Task reports.** See paths observed in Git alongside the worker’s own checks and remaining work. Missing information stays unknown. A shared checkout can contain changes from other people.
- **48 · Handoffs.** A replacement can resume the previous worker’s verified checkout, including local edits and untracked files. A fresh checkout remains the default for isolated workers.
- **49 · Review.** Link a separate reviewer to a specific answer. Send explicit revision instructions after a change request. New answers invalidate earlier review requests.
- **50 · Overview.** Open blockers, requests and results from a [cross-project summary](docs/workspace.md#catch-up-across-projects). Change the time range in Activity.
- **ICHOR 0.10.** Reduce Metal work on unchanged frames, size the glyph atlas dynamically and compact archived text styles. New holders keep the latest complete rows when the recovery screen and full history exceed the attach queue.

## 2.0.0-alpha.45.1 · Build 107

- Fix **Team → Plan → Refresh Tools…** when the local Codex index has been checkpointed and its temporary WAL files are gone. The desktop can verify the saved conversation and its project without creating a journal.
- Apply the same read-only lookup to imported sessions, conversation labels and usage. If the index cannot be read, the dialog now distinguishes that failure from an unverified conversation ID and keeps the terminal open.
- Keep the Alpha 45 team catalog and Linux helpers. Existing terminals retain their current processes.

## 2.0.0-alpha.45 · Build 106

- **41 · Team capacity.** See busy and free places by profile. A compact team query skips completed history and separates idle conversations from active work.
- **42 · Worker selection.** Preview an assignment by workload. Opt into automatic selection from the approved roster or a smaller ordered list. An explicit blocker excludes a profile from automatic selection while the reporting session stays open.
- **43 · Shared files.** Declare relative paths and receive an advisory when running assignments overlap. A follow-up keeps its paths unless the lead replaces or clears them.
- **44 · Result delivery.** Send a short result and an optional file reference directly to another worker or the lead. The recipient can acknowledge it once and list outstanding deliveries.
- **45 · Team → Tasks.** Compare assignment times, concurrent work and measured tokens. Coverage counts show where telemetry is missing.
- **ICHOR 0.9.** Improve Unicode width and reflow, tab stops, mode reports, Cyrillic shortcuts and paste handling on macOS.

Existing terminals keep their launch configuration. To use the extended team tools in a running lead, wait for its reply and follow [Refresh Tools](docs/agents.md#check-a-lead-after-upgrading).

## 2.0.0-alpha.40.1 · Build 101

- **Team → Plan → Refresh Tools…** now shows a confirmation or a dialog explaining what prevents the restart. Cancel keeps the lead running.
- A local worker that replied and then exited without updating its report no longer blocks refresh. NEKYIA checks the worker’s lock, preserves the report and still protects open terminals with unsent input.
- This desktop patch keeps the Alpha 40 tool catalog. Existing Linux helpers need no update.

## 2.0.0-alpha.40 · Build 100

Alpha 36 through 40 ship together. Existing terminal processes keep their running helpers. Use [Team → Plan](docs/agents.md#share-a-plan) to check a lead’s tools before restarting its CLI.

- **Alpha 36** shows whether the current lead received the team tool list for this build. Refreshing tools requires confirmation and a resumable conversation. Save any unsent input first.
- **Alpha 37** puts the lead’s project plan in the team panel. Read dependencies, follow task links, add notes and change step status. Conflicting edits reload the latest revision.
- **Alpha 38** adds opt-in macOS alerts for worker results, failures, blockers and requests. Leads can wait for changes with `wait_for_updates` without reading a terminal or passing a large cursor through the conversation.
- **Alpha 39** adds `resume_team` to compare the saved plan with current workers, recovery options and available profiles. Idle sessions stay accessible and release their assignment slots.
- **Alpha 40** adds `handoff_agent`. Send a new task to an available profile with a short note and an optional report excerpt. The saved link between assignments prevents a second transfer from the same job.

## 2.0.0-alpha.35 · Build 95

Alpha 26 through 35 ship together. Active sessions keep their original CLI and helpers. Start a fresh lead and workers for the full tool set.

- **Alpha 26** prioritizes a real PTY update on the input row during a stream. Display sync remains on. See [key-to-presentation timings](docs/ichor.md#key-event-to-displayed-echo).
- **Alpha 27** compacts more log lines and reuses retained rows on height-only resizing. See the [ICHOR 0.8 measurements](https://github.com/Neky777/ichor/blob/17882e2a23f73b8e7808d941ac71b81e84781717/docs/alpha35.md).
- **Alpha 28** adds `wait_for_events` with one deadline and independent cursors across up to 20 live workers.
- **Alpha 29** adds a multilingual synthetic agent replay to the terminal comparison. Results separate core parsing, concurrent holders and presentation.
- **Alpha 30** adds directed help, pending requests and replies with optional artifact references to the project inbox.
- **Alpha 31** reconciles orphaned worker leases and records explicit blockers. A lead can reassign an ended task once with a fresh brief and an approved profile.
- **Alpha 32** adds bounded, versioned `read_report` pages while preserving full `get_result` access.
- **Alpha 33** adds a private, revisioned project plan with dependencies, checkpoints and a compact resume response.
- **Alpha 34** adds task filters, coverage of reported token totals, and links to reports and agent requests in Overview.
- **Alpha 35** bundles the new workspace guide, Linux helpers and matching Mac bridge. [Team workflow](docs/agents.md#resume-a-team-run) covers how existing sessions and new capabilities interact.

## 2.0.0-alpha.25 · Build 85

Alpha 22 through 25 ship together in this private update.

- **Alpha 22** adds opt-in [display and holder measurements](docs/ichor.md#measure-a-build). The input path tries the first nonblocking PTY write immediately and passes single complete data frames straight to the ICHOR mailbox.
- **Alpha 23** releases the Metal display resources of covered or hidden panes after a two-second grace period. Scrollback can retain just the written prefix of short rows. Search, terminal state and processes stay live.
- **Alpha 24** draws supported emoji in color, extends combining and variation-selector handling, and disambiguates additional function and keypad keys in applications that request it.
- **Alpha 25** adds [one-shot worker waits](docs/agents.md#wait-for-a-terminal-event) for explicit command markers, user attention and reports. Update the Linux helpers before starting a new remote team. Existing leads and workers keep their original capabilities.

## 2.0.0-alpha.21 · Build 81

Alpha 18 through 21 ship together in this private update.

- **Alpha 18** paces sustained output at the current display's cadence. A two-drawable Metal queue limits how far a pane can get ahead of the screen. Idle panes pause their display link. See the [measurement method and limits](docs/ichor.md).
- **Alpha 19** removes a packet copy on the ICHOR path. Worker reads now need only a row of cells and a change mask. [Ownership measurements](https://github.com/Neky777/ichor/blob/a665d160abc851e47f456acfe5a37b38f5ee6e92/docs/ownership.md) explain why visible panes keep their own parser.
- **Alpha 20** adds native **⌘F**, **⌘G** and **⇧⌘G** in ICHOR with case matching, soft wraps, independent highlighting and an **Esc** return to the prior reading position. Improved Unicode widths include additional Cyrillic combining marks.
- **Alpha 21** lets a lead request [specific visible rows and recent shell events](docs/agents.md#read-a-range-and-command-events). The desktop session protocol is unchanged. Existing sessions keep their processes. Launch a new lead and worker to use the new tools on Mac or an updated Linux host.

## 2.0.0-alpha.17 · Build 77

Alpha 14 through 17 ship together in this private update.

- **Alpha 14** reflows primary terminal history on width changes, joins wrapped paths and links for selection and copy, and improves Ctrl-key handling. Two interrupted startups can trigger a temporary SwiftTerm launch without overwriting the renderer preference.
- **Alpha 15** reuses clean Metal rows and prioritizes the first echo after typing in a visible pane. [Measurements](docs/ichor.md) distinguish parsing, incremental PTY updates and actual drawable presentation.
- **Alpha 16** adds [read_terminal](docs/agents.md#inspect-a-live-worker) for the lead's own live workers. It returns a visible screen or changed rows and separates task status from optional OSC 133 command information.
- **Alpha 17** uses ICHOR in remote and worker panes and in new local and Linux PTY holders. **Settings → Terminal → Terminal Engine** changes the desktop renderer. Existing PTYs stay attached to their original helpers. Start a fresh lead and worker to use the new bridge tools.

## 2.0.0-alpha.13.1 · Build 73

- Fixed a crash when a trackpad gesture moved farther sideways than vertically over a local ICHOR pane. The embedded view now stops that event before AppKit can deliver it back to the same terminal.
- Fixed the same routing loop for unhandled Command shortcuts. Added regression coverage for scrolling in the embedded terminal lab.

## 2.0.0-alpha.13 · Build 72

Alpha 11 through 13 ship together in this update.

- **Alpha 11** uses macOS font smoothing for denser strokes, marks inactive cursors with an outline and resets trackpad accumulation on direction changes.
- **Alpha 12** routes text, composition, keys, focus, mouse events and paste through the native ICHOR view. Added terminal replies, title updates and clickable links. Images and files keep their existing attachment path.
- **Alpha 13** routes local interactive output to one desktop parser at a time. Agent activity and previews follow the active grid. Switch engines on the same PTY, including recovery after a renderer failure. A handoff copies the screen and up to 1,200 history rows. See [scope and limits](docs/ichor.md#ownership-and-fallback).
- Settings, remote sessions, worker terminals and the Rust recovery protocol are unchanged.

## 2.0.0-alpha.10 · Build 69

- Local interactive terminals now open in [ICHOR](docs/ichor.md) with the configured font, cell size and agent colors. SwiftTerm still handles input and replies. Remote sessions and workers keep SwiftTerm.
- Switch one pane from its **…** menu or update all local panes in **Settings → Terminal → Local Terminals**. The session keeps its PID and draft.
- Fall back to SwiftTerm if the ICHOR parser or renderer fails or its pending output exceeds 1 MiB. Terminal Find also uses SwiftTerm.
- Added an isolated terminal lab and recovery checks for Metal presentation, Unicode output, switching and reattachment.

## 2.0.0-alpha.9 · Build 68

- Manage skills and MCP servers on a verified paired station. Open the same folder in a separate SSH project for new agents without replacing the original session.
- Retry existing visible connections after wake while network routes return. Keep every recovery attempt attach-only.
- Normalize neutral Codex prompt backgrounds in Soft as well as Mono, keeping colored accents in Soft and leaving Original unchanged.
- Handle split terminal replies so they no longer look like a draft. Keep real user input protected from follow-ups and idle cleanup.

## 2.0.0-alpha.8 · Build 67

- Added Swarm to the project menu. Choose 2–8 peers, 1–3 rounds and a deadline. Follow their reports, reopen the run or stop it without a lead agent.
- Enabled project tools over verified SSH on paired Server AI hosts. Each swarm uses the agents installed on its own host.

## 2.0.0-alpha.7 · Build 66

- Added searchable Markdown notes to the project menu and agent tools. Agents retrieve short excerpts on demand.
- Added revision checks, history, reversible archives and a read-only path for agents with limited access.

## 2.0.0-alpha.6 · Build 65

- Settings → Agents → Agent Feedback shows project feedback, roster requests, direct messages and skill proposals. Only the user changes the roster.
- Leads and workers can exchange short project messages without writing into another terminal or automatically starting model turns.

## 2.0.0-alpha.5 · Build 64

- Task capacity follows running assignments. Completed conversations remain available for follow-ups, including when a protected draft prevents a terminal from closing. A roster change immediately makes unused capacity available to the new profiles.
- Codex Mono uses the terminal background for dark grey input and message surfaces. Original and Soft keep the native surfaces.

## 2.0.0-alpha.4 · Build 63

- **Settings → Skills & MCP** separates skills from MCP servers. Add a GitHub repository, folder, manifest link or ZIP. Review individual instructions and file lists, then install selected skills for the chosen agents. The initial selection covers all six agents and all projects on the selected device.
- Collections keep nested skills separate. The limit per skill is now 512 files and 8 MiB. Other local installations are listed as external and open in Finder.
- **NEKYIA Skill** lets you edit or restore the shared agent guide for future launches. Agents can propose a GitHub skill for your review. The proposal cannot install anything.
- **Settings → Personalization → Agent Colors** adds Mono, Soft and Original. Changes apply to open agent panes without restarting processes. Shells retain their colors.

## 2.0.0-alpha.3 · Build 62

- **Install Update…** accepts a local signed `.nekyiaupdate` package. NEKYIA checks the app identity, key and build number before offering a restart. It retains the previous app bundle for recovery.
- **Export Diagnostics…** writes a local JSON report with app and system versions, architecture, counts and helper availability. You choose whether to share it.
- Distribution tooling produces an app image, signed update and checksum manifest. Full packages require the separate station client.

## Alpha 2

- **Settings → Agents → Agent Access** controls new local and built-in SSH launches. Choose Ask, Workspace or Full Access. [Each CLI maps these choices differently](docs/agents.md#access-at-launch).
- New profiles start in Ask. Existing workspaces without a previously stored choice retain Full Access during migration. Running processes keep their current policy.

## Alpha 1

- The desktop is named **NEKYIA**. Existing Prism workspace identifiers and preferences remain in use.
- Git Diff, Files, Editor and Browser share a pane header with a close button and a menu. Double-click the header to resize the pane.
- The browser's close button removes the whole pane. `⌘W` closes the current tab. The editor prompts before discarding an unsaved document.

## Earlier builds

Earlier Preview and Prism builds introduced persistent terminals, live teams, the project canvas, paired workspaces and onboarding. This source snapshot starts with the 2.0 alpha.
