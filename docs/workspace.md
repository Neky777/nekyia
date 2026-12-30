[Developer guide](README.md) / Workspace

# From a project to a working desk

## First launch

Choose a language and an optional name. With an installed CLI, choose **Open a folder…**, then pick an agent or a terminal. If no CLI is installed, **Open folder in terminal…** starts a local shell in the folder you choose. Canceling the picker leaves Welcome open without saving your choices. **More options** includes creating a project. Add agents later through **NEKYIA → Manage CLI Agents…**.

Welcome installs and updates use Homebrew after confirmation. Cancel a running setup with **Cancel** or Escape. After a failed install, **Try again** starts another attempt. An installed CLI may still ask you to sign in when you run it.

In Settings, focus a sidebar item and press ↑ or ↓ to move between sections.

On an empty **Overview**, choose **Open folder** for existing work or **New project** to create a folder. When GitHub CLI is unavailable, creation stays local. If you requested GitHub and the repository name is valid, install and sign in to `gh`, then choose **Retry GitHub Connection** in the project menu.

## Project graph

In a project or on **My Desk**, choose **Graph** in the toolbar, **View → Project Graph** or press ⌥⌘G (⌥⌘П on a Russian keyboard). On a shared desk, focus a terminal or tool to choose its project. On **Overview** or an empty desk, the shortcut opens a project picker.

The view shares the lead's existing terminal. Toggle the left pane when you need more space. On narrow windows the inspector can cover the graph. Use Escape in the graph to dismiss details and move up a level. Press ⌥⌘G again to return to the previous view and focus. The design canvas stays separate.

- **Architecture** indexes supported local source files on demand. Double-click a folder or choose its chevron. Select a file for its summary, symbols, local imports, consumers, code preview and recent Git history. Double-click a linked file to follow connections. ⌘F searches paths and symbols. Use refresh after edits.
- **Tasks** draws plan dependencies and associated jobs from recorded data. Inspect a step, an assignment or a blocker. Open a linked GitHub issue or pull request when the report includes one.
- **Agents** shows the project lead, sessions, recorded workers and available Swarm peers. Inspect a node and jump to its available terminal. **Follow** tracks reported activity and highlights known paths in Architecture. A path is an assignment or reported result. File reads are not monitored. Swarm peers retain their independent roles.

Command-click up to 32 items and choose **Insert into prompt** to put a quoted path list in the lead terminal. Check the draft and submit it yourself. If there is no suitable pane, use **Copy paths**. The graph makes no model requests. Queries, summaries and links come from local parsing, project records and existing team helpers.

The local scan skips hidden files and common build directories. It limits indexing to 1,500 source files of up to 384 KiB each. The inspector previews up to 64 KiB and six Git entries. Import resolution is best effort. Dynamic imports, generated symbols and external packages may be absent. Server projects can show tasks and agents from available reports. Source indexing requires a Mac checkout.

## Open a GitHub repository

Press `⌘N`, select **From GitHub** and paste `owner/repository`, an HTTPS GitHub link or a GitHub SSH clone address. NEKYIA normalizes these to HTTPS. Choose the device, parent folder, checkout name and first agent. The clone keeps the repository history and origin. No repository is created or pushed. Private repositories need Git access on the selected device. For an existing checkout, open the folder directly with `⌘O`.

On the Mac, creating a new private repository from **New Project** initializes the default branch on GitHub. Local project files stay on the Mac. On [a Linux server](remote.md#create-a-project-on-linux), enable **Private repository on GitHub** to create and check out a repository using the server’s account. See [GitHub orchestration](agents.md#follow-orchestration-from-github-mobile) before enabling automatic publication.

## Open links from terminals

**Settings → Browser → Links from Terminal** saves independent destinations for localhost and external sites. Choose **In NEKYIA** or **In Mac Browser** for each. By default, local previews open inside NEKYIA and websites use the default Mac browser. For Linux previews, keep NEKYIA open to maintain the SSH tunnel.

## Try it with a shell

Open a disposable folder with `⌘O`. Choose a terminal, run `pwd` and compare the result with the folder you picked. Run `echo $$` and keep the process ID on screen. Pin the terminal with `⌘D` and switch to **My Desk** with `⌘2`. Running `echo $$` there should give the same ID.

Pin a terminal from another project. Each one keeps its own working directory. To remove a terminal from the desk, unpin it. **Close Terminal…** also stops the underlying process.

## Arrange the workspace

- **Overview** shows activity across projects. The sidebar lets you search, pin and expand projects. Session names can be shortened, renamed or restored. Quick Open also searches the original title.
- **My Desk** combines selected sessions and tool panes. Click anywhere in a terminal to focus it. Drag normally to select text. The [device menu](remote.md#connect-a-project) at the bottom of the sidebar opens saved servers and remote projects. Use Shift with a drag, or enable three-finger drag in macOS and **Move windows with three fingers** in NEKYIA to move a pane. The first few points of trackpad movement allow time for the third contact to arrive. Drop in the center to swap panes or at an edge to create a split. Drag a divider to resize.
- **Projects** keep their own session lists. Use a named desk to arrange one set of tools for development and another for review. An agent can keep working when its pane goes out of view.
- **Canvas** is a separate design surface. Click the prototype to interact with it, then click a terminal to type there. [See the agent workflow](canvas.md).

## Find the active terminal

Click a terminal. A short line marks the focused pane and the sidebar highlights its session. The agent icon identifies the CLI. The header shows session activity. At a four-way split a small star marks the shared resize handle. Drag there to move both dividers together.

The toolbar names the main tools. **Graph** shows the project, **Canvas** opens design work, **Browser** opens the embedded browser and **Team** opens the team editor for the active project. On My Desk, focus the project pane first. In narrow windows choose **Tools**. For multiple panes, **Arrange** (⌘0) restores the grid. Additional commands are in **…** and ⌘K. Choose **… → Pane actions** for commands specific to the focused terminal. On a project grid, choose **Expand Pane** to concentrate on one terminal and **Restore Layout** to return. On My Desk, use `⌘Return` to toggle expansion.

For local Git projects, the header shows the branch and line totals for tracked changes against HEAD when space permits. Choose **Review** to inspect files and diffs. Remote projects load changes on request.

With recent sorting, the sidebar keeps pinned projects, the five most recent unpinned projects and the current project visible. Choose **More** to reveal older projects. Search includes the entire list.

## Adjust the workspace

The sidebar gear and ⌘, open **Settings**. Open **Personalization** to choose Graphite, Black or Midnight, show colored agent icons, adjust inactive pane dimming and divider contrast, or reduce motion. Scroll down for canvas backgrounds. Overview uses the same theme and panel margins as your terminals. The changes take effect immediately.

In **Settings → Personalization → Pane titles**, choose **Split only** to reserve a title row in a grid, **Always** for permanent labels or **Hold ⌘** for a temporary overlay. Holding Command reveals hidden labels without changing terminal rows or columns. A stopped session keeps its restart control available.

## Catch up across projects

When a local Codex session has stopped without an identifiable conversation, the restart control offers a conversation picker and a separate action for a new conversation. Returning to a desk restores keyboard input to a visible browser or editor when possible.

Open **Overview → Summary** to find requests and blockers first, followed by stopped work, open jobs, recent completions and unknown states. Each group starts with three rows. Expand a group or select a row to open the relevant report, inbox or paired project.

The Activity selector changes the period for both sections. Blockers, open jobs, requests on open jobs and unknown data stay visible. Requests on closed jobs are events within the selected period. Their presence does not establish that a message is unread. A reply can leave a worker open for another turn. Projects whose reports have yet to load are labeled separately. If a feed disconnects, the last update time shows how old the snapshot is. Reconnect to get current tasks. Select a blocker request to open its inbox when available.

The summary uses local report data. Opening it makes no model calls.

## Review a change

Choose **Review** in the header or open the Git panel on your desk. **Changes** shows the working tree and **History** shows commits. Navigate the patch, mark files as viewed and open a source file in the editor. Marking a file as viewed leaves the Git index alone. Choose **Done** or press Escape to close the review sheet. On a desk, use **×** on the tool header to close the panel.

Hidden local Git panels stop watching for changes and refresh when visible again. You can still request a refresh manually. A collapsed [Swarm Chat](agents.md#swarm) checks for unread posts on the visible project. Chat checks pause when you switch projects or hide the window and stop when the run ends. The agents keep working while the chat is hidden.

Each file editor has its own undo history. When a station finishes saving, any newer edits stay marked as modified. If an agent edits a file after you opened it, review the new version before overwriting it. Save any pending changes before restarting the app. Browser tabs close on restart. See [remote support](remote.md) for differences between SSH projects and paired stations.

## Keyboard reference

Open **Quick Open** with `⌘K`. Start with `>` to search commands across a busy workspace. Try `> install` or `> login` to reach **Settings → Agents**. Escape returns focus to the previous pane. New terminal, new agent and project shortcuts are disabled while search, a settings window or a sheet owns input.

| Shortcut | Action |
| --- | --- |
| `⌘1` / `⌘2` | Show Overview / My Desk |
| `⌘O` | Open a folder |
| `⇧⌘O` | Attach files to the focused, connected terminal |
| `⇧⌘T` | Choose an agent |
| `⌘T` | Start a terminal, or open a tab when the browser has focus |
| `⌘K` | Quick Open |
| `⌘J` | Go to the next active session, prioritizing input requests |
| `⌘D` | Pin or unpin the selected terminal on the desk |
| `⌥⌘G` | Toggle the project graph |
| `⌥⌘B` | Toggle the browser |
| `⌥⌘C` | Toggle the project canvas |
| `⌘,` | Open settings |
| `⌘Q` | Quit and keep sessions running |

[Commands.swift](../Sources/Desktop/Commands.swift) defines menu actions and their focus rules. The sidebar, desk and pane tree live in [Sidebar.swift](../Sources/Desktop/Sidebar.swift), [DeskGrid.swift](../Sources/Desktop/DeskGrid.swift) and [PaneTree.swift](../Sources/Desktop/PaneTree.swift).

## Stop work deliberately

| Action | What survives |
| --- | --- |
| Unpin a terminal | The session remains in its project |
| Close a tool with **×** | Other panes and terminals keep running. An edited document prompts for a save |
| **Stop Process…** | The pane stays in the layout |
| **Close Terminal…** | The process stops and the terminal leaves the project and desk |
| **Quit and Keep Sessions Running** | Live session helpers can still be reached when you reopen NEKYIA |

Available actions depend on the session type. A paired station controls its own processes. [How recovery works](terminal.md)
