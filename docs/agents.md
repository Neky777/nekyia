[Developer guide](README.md) / Agents and teams

# Agents and teams

Each CLI runs in its own terminal. Log in through the CLI using the account you intend to use on that host. The welcome screen detects local tools and offers installation or updates through Homebrew with confirmation. To start with no provider, choose **zsh**.

In **Settings → Agents**, select **This Mac**, **Server AI** or a saved Linux host. **Refresh** checks executables on that device. For a missing CLI, choose **Install** and review the destination and vendor command. Wait for the setup terminal to verify that the CLI is visible on that device. Choose **Set Up** in that window to sign in on the same device, or **Close** to do it later. If verification fails, **Check Again** repeats discovery without running the installer again. Follow the CLI sign-in prompts in the temporary terminal. In Pi, enter `/login`. For remote Codex and Agentastic, use the link or device code on your Mac. The remote host keeps its own login. For Cursor, discovery and sign-in skip links that point to Grok and accept a generic `agent` link only when its target identifies Cursor. DAIMON ships with the Mac app. The shell needs no agent account.

The setup terminal stays out of project sessions and agent reports. A detected executable does not guarantee an active subscription. An unreachable host has no installation actions until a successful refresh. Installers need the host's normal internet access and shell tools. Codex uses npm and installs into `~/.local`.

| Terminal | Executable | Team role |
| --- | --- | --- |
| Codex | `codex` | Lead or worker |
| Claude Code | `claude` | Lead or worker |
| Pi | `pi` | Lead or worker |
| OpenCode | `opencode` | Lead or worker |
| Antigravity | `agy` | Lead or worker |
| Cursor | `cursor-agent` | Lead or worker |
| Devin | `devin` | Lead or worker |
| Agentastic | `agentastic` | Lead or worker |
| DAIMON | `daimon` | Lead or worker on this Mac |
| zsh | `zsh` | Standalone shell |

The first eligible agent in a project is its orchestrator, even before you assign work. With no workers, **Can Edit Code** follows the agent's existing access settings. A shell cannot lead. Under **Team → Orchestration → Roster**, select another conversation or start a new lead. Adding workers enables **Coordinate Only** on all nine local leads. Changing a role may require restarting the CLI. For Agentastic and Devin, prefer a new window when a restart is required. NEKYIA cannot verify history restoration for those two clients.

For an eight-session Particle team, choose **New Window · Agentastic**, keep **Particle-1 · Free** with **Max** reasoning, then add one Agentastic row with a count of seven and the same model. Apply the roster. This reserves seven worker slots alongside the lead. The CLI and account determine how many can run concurrently.

All nine agents can work individually. On the Mac, NEKYIA skips a `cursor-agent` symlink that resolves to Grok and looks for another Cursor installation on the search path. It accepts an `agent` alias only when the target is inside a `cursor-agent` installation. Discovery checks the current links without launching either CLI. If a tool is missing, check `command -v` for the executable on the machine that will run it. The corresponding [launcher](../Sources/Desktop/Agent.swift) handles executable resolution, launch arguments and supported history formats.

### Terminal leads

Choose a new window for Antigravity, Cursor or DAIMON. A simple console opens in the terminal. Enter a task at `›`. Each complete answer can request one team tool. NEKYIA waits locally while that tool runs. Use `/quit` to exit. A failed client turn returns to the prompt. Check the task list before repeating a request.

The console starts a new conversation. DAIMON resumes the same native chat ID for subsequent turns in that console. Cursor and Antigravity receive a bounded transcript of recent turns. Switching from a standalone session does not import its history.

**Coordinate Only** requests plan mode from Cursor and Antigravity, with the sandbox flag for Antigravity. DAIMON uses read access. An incompatible CLI fails the launch check. The offline checks cover the arguments and team protocol. They cannot establish whether a specific provider enforces every restriction during inference.

### DAIMON

Choose **+ → DAIMON** in a local project. The app checks for a bundled executable first, then searches PATH. DAIMON uses its own ChatGPT sign-in. Use `/login` in a fresh chat and choose the account in your regular browser. Existing DAIMON credentials work without another login. Use Tab or `/effort` to choose low, medium, high, xhigh, max or persistent.

NEKYIA remembers the saved chat ID for each terminal. `/session` displays it and `/new` clears the link without deleting the saved chat. DAIMON checks the account, project directory, access and pending edits before restoring context. If a check fails, return to the original settings or open a new terminal. Close DAIMON terminals before reverting to a desktop version that predates this agent.

DAIMON can also lead a local team or work in a local slot. Its worker sends the final response to the team automatically. SSH, extension setup and the desktop usage reader remain unavailable. The terminal reports its own generation rate when available.

### Agentastic

Install [Agentastic](https://www.agentastic.dev/docs/features/agentastic-agent) on the machine running the task. On macOS, run `brew install agentasticai/tap/agentastic` and `agentastic login`. Check **Settings → Agents** and open a terminal or add a worker in Team or Swarm. NEKYIA also checks the vendor’s default `~/.agentastic/bin` on Mac and Linux, including non-interactive SSH sessions. Tested with CLI 0.28.1.

NEKYIA starts solo sessions, new leads and new workers on **Particle-1 · Free** with Max reasoning. The explicit model ID is `agentastic:particle`. The CLI's Auto router can pick a different model. The worker menu reads `agentastic debug models --offline` and keeps this default available even if discovery fails. Other models can have different costs. Particle AI may retain prompts and code and use them for training. Check the provider's terms before sending sensitive project material.

Workers use a project-scoped `team_channel` tool for peer messages in Team and Swarm. This tool cannot delegate work. In Ask mode the CLI may require confirmation in the worker terminal before using it. Workers run with `--no-daemon` and report completed turns through the CLI's native notification hook. Manage sign-in and extensions in the CLI. NEKYIA does not estimate Agentastic token usage.

### Devin

Install and sign in to [Devin CLI](https://docs.devin.ai/cli/reference/commands) on the machine running the task. Check **Settings → Agents**, then select **Devin** in a new terminal, a worker row or Swarm. For a new worker, NEKYIA selects **SWE-2.1 Max** (`swe-2-1-max`). A configured pool keeps its saved model. On this Mac the model picker reads variant IDs from `devin models list --format json` and accepts a custom ID. An offline suggestion does not confirm account access.

Devin runs in-process so the worker inherits its assigned project channel. Ask and Workspace use normal permissions. Full Access requests Smart mode. Approval prompts may still appear in the worker terminal. The CLI owns authentication and billing. NEKYIA does not infer spend from a subscription price.

A Devin lead starts with a private, terminal-specific `XDG_CONFIG_HOME` under the team state directory. NEKYIA writes the bridge configuration and instructions there and checks the effective MCP list before launching. Coordinate Only disables known native mutation tools and subagents and rejects additional active MCP servers. Can Edit Code uses the configured access policy. Standalone Devin keeps its normal configuration. The isolated lead may need a separate sign-in. Login and live model behavior have not been tested in this experiment.

## Access at launch

**Settings → Agents → Agent Access** affects future local and built-in SSH launches. Running agents retain their launch options. A new profile starts in **Ask**. The one-time migration for an existing workspace without a saved choice selects **Full Access**. An explicit selection survives subsequent launches.

| Mode | Codex and Agentastic | Pi | DAIMON | Other CLIs |
| --- | --- | --- | --- | --- |
| Ask | Read-only with escalation requests | Asks for actions beyond reading and searching | Read only | Use the CLI's own policy |
| Workspace | Workspace writes with escalation requests | Same as Ask | Read only | Use the CLI's own policy |
| Full Access | Runs without a sandbox or approval prompts | Automatically approves actions | Edits and commands without approval | Uses the CLI's available automatic approval options |

Full Access can allow commands outside the project without confirmation. The host user, macOS permissions, CLI configuration, MCP tools and paired station each have separate controls. A plain shell uses the current user's OS permissions. Running a CLI by hand in a shell bypasses NEKYIA's launch choices.

## Skills and MCP

A skill is a folder with a `SKILL.md` file describing when and how to do a task. It may include supporting scripts and examples. An MCP server provides callable tools. Configure each in its own tab under **Settings → Skills & MCP**.

1. Check the device and scope. **All projects** applies to the selected device. Choose a project instead to limit installation to its directory. Both built-in SSH and paired Server AI use the library on the selected machine. A station must match its local pairing and pass the SSH checks. The app never substitutes the Mac library when a connection fails.
2. Click **Add**. Paste a public GitHub repository, folder or `SKILL.md` link and click **Find skills**, or choose **Folder or ZIP…** on the Mac.
3. In a collection, click a name to read the instructions and file list. Check only the skills you want. A single result starts selected. Review the source and scripts before trusting them.
4. Codex, Pi, OpenCode, Antigravity, Claude Code and Cursor start selected. Adjust the selection and click **Install**. This copies the chosen files without executing them. Start a new session to pick up the change.

Team roles and managed extensions are separate capabilities. On the Mac, DAIMON also reads skills in `~/.agents/skills`. Install for Codex under **This Mac → All projects** and start a new DAIMON chat. This does not configure MCP for DAIMON.

GitHub imports pin the preview and download to one commit. Each manifest owns its subtree up to the next manifest. The installer skips repository metadata such as `.gitignore` and rejects links, unsafe paths and duplicate names within a package. Each skill allows 512 files totaling 8 MiB. Local imports allow 4,096 files and 64 MiB across the selection. ZIP entries are read in memory through the system libarchive. A batch reports individual failures and keeps successful installs.

Use the switch or the actions menu to manage NEKYIA receipts. GitHub installs can check their source for updates. Local imports have no remote update source. Search by name or agent. Local skills found outside the registry show the names of the agents that have them. A shared folder counts once. Separate folders with the same skill name share one row. Choose **Files** or the location count to reveal a specific folder in Finder or open its `SKILL.md`. The app keeps each copy separate. Managed installs keep their own controls. Discovery alone does not tell you whether the CLI loaded the skill.

### NEKYIA Skill

Alpha 91 restores delivery of the bundled guide after it exceeded the agent launch limit. It leaves saved overrides in place. To check a packaged app, run `python3 scripts/check-workspace-guide.py build/release/NEKYIA.app`. This starts a disposable MCP connection and two local CLI stand-ins. It also exercises a 4,096-byte custom guide and a 4,097-byte UTF-8 input without using an account or contacting a model.

The **NEKYIA Skill** button opens the [shared guide](../Resources/NEKYIA-SKILL.md). Edit the text, then save. **Restore default** loads the bundled text into the editor. Save it to discard the override. The limit is 4,096 UTF-8 bytes. This text is shared with agents, including new built-in SSH sessions, so keep credentials out. Running processes keep their starting context.

NEKYIA passes the guide to new agents through `NEKYIA_AGENT_GUIDE`. Codex receives MCP instructions, Claude Code and Pi receive an additional system prompt, and a worker receives it with its first assignment. Standalone OpenCode gets an instruction file in `~/.nekyia-preview/guide-v1`. Standalone Cursor and Antigravity discover `nekyia-workspace` in their native skill directories on the host. Their CLI decides when to read it. An existing unrelated file is preserved. Shells and paired stations do not get the shared guide.

The team tool `request_skill` takes one public GitHub URL. It returns a review link and can queue a suggestion in the local project's private canvas directory. NEKYIA can open the review sheet while the project is active. You can also click the link in the terminal. Neither path downloads files before review or authorizes installation. The proposal flow does not restrict commands that an agent could run under its existing access level.

### Agent colors

**Settings → Personalization → Agent output colors** changes how NEKYIA renders terminal output. Mono is the default for new profiles. Soft preserves muted accents. Original shows the colors emitted by the CLI. A process started with color output disabled may need a fresh launch for Original to show color. zsh is unchanged.

## Follow one task

1. Open a project and start a supported lead. In the project's team panel, select the conversation under **Orchestrator**.
2. Choose **Coordinate Only** to have the lead delegate implementation or **Can Edit Code** to allow it to work directly. This choice applies to the lead's role. Check the access policy of each process separately.
3. Under **Roster**, add a worker. Choose the CLI, model, reasoning level and count. **Same as CLI** keeps the tool's own default. Use one slot to try the workflow before adding concurrency.
4. Review **Publish tasks and PRs to GitHub** before applying. This is checked for a new roster. For local-only work, uncheck it and choose whether to give each task a worktree from local `HEAD`. On a fresh profile, both modes use separate worktrees. **Settings → Agents → Separate worktrees without GitHub** sets the default for new local-only teams. Switching GitHub publishing on and then off restores the choice you made in the roster. Isolated checkouts exclude uncommitted edits in the original directory. Workers without isolation share files.
5. Apply the roster and give the lead a bounded task, such as “Ask one worker to list the tests for session recovery. Return the file paths without editing anything.” Follow the task under **Tasks** and inspect the worker terminal. Review its output before accepting the result.

Worker slots describe capacity. Workers start when assigned and compatible terminals can be reused. A new roster allows up to 20 workers in total. A migrated roster can retain a shared limit of four. CLI availability, supported model options and provider quotas still apply. Each worker can consume its own account quota.

Before starting a team with separate worktrees, open the repository root and make the first commit. NEKYIA checks the project before applying the roster and again before reserving a worker slot. If a check fails, correct the project and retry. Switching between **Roster**, **Tasks**, **Plan** and **Swarm** preserves pending edits. Switching views never applies the roster.

If a plan update removes or renames a step with a draft, open **Plan → Unsent Notes**. Copy the note before closing Team. These notes stay in this editor only and are never submitted to a replacement step.

If you press Escape, close the editor or quit with pending changes, choose **Keep Editing** to return to your work or **Discard** to leave it behind. Submit any plan notes before applying a roster. If a note is still pending, **Apply and Discard** applies the roster and drops that note only after the roster update succeeds.

## Follow orchestration from GitHub Mobile

Open **Team → Orchestration → Roster**, select **Publish tasks and PRs to GitHub** and apply the roster. Existing rosters and presets saved before this setting keep their previous behavior until you enable it. Swarm is unchanged.

Use a Git repository root with matching push and fetch URLs on a single github.com `origin`. The default branch needs a published commit. Enable Issues and sign in to `gh` on the machine that runs the project. That machine also needs noninteractive Git access to fetch and push. For a server project, configure both on the server. NEKYIA uses the repository's existing visibility and the host's account. A failed setup stops the assignment before the worker starts.

1. Open the repository in GitHub Mobile and look in **Issues** for `[NEKYIA]`. Each author task gets its own issue and `nekyia/<task-id>` branch at the current default branch tip. Give the lead a short public task title. Only published commits are available to the worker.
2. On a successful report, NEKYIA commits changes in the worker checkout, pushes the task branch and converts the issue into a pull request with the same number. Open **Pull requests** for the diff, checks, review comments and merge. The desktop **Tasks** panel links to the issue or PR. If there are no edits on the first result, NEKYIA closes the issue. A blocker or reported check failure leaves a comment and holds back the changes.
3. The orchestrator can inspect the diff and approve or request changes. An independent reviewer checks out the submitted commit in a separate directory. With delegated merge authority it can merge only after an approved verdict. A new author turn invalidates the previous decision. Corrections on the same assignment update the original PR.

GitHub displays milestones. The live terminal stays in NEKYIA. NEKYIA publishes the task title, CLI, branch, identifiers, check counts and decisions. It does not post prompts, raw reports or shell output as comments. The pushed code itself is visible to everyone with repository access. The bridge skips files it provisioned for skills and MCP and rejects common key and credential filenames. It does not scan arbitrary file contents for secrets. Declare precise edit paths. With no paths declared, eligible untracked files in the worker checkout can also be committed.

The desktop reads review decisions for the matching worker, leader, revision and turn. A confirmed merge moves the completed assignment out of **Needs attention**. Earlier requests on that assignment stay in its history. A newer turn needs its own review.

### Lead controls for a GitHub team

Start with `get_team`. Check `get_result.github` for the task URL, phase, commit SHA and any error. Use the original author ID with `github_task`. The `diff` action accepts a byte offset and returns `nextOffset` for longer patches. Request a separate review if the patch is too large or binary.

```json
{"name":"github_task","arguments":{"id":"<author-id>","action":"diff","sha":"<head-sha>"}}
{"name":"github_task","arguments":{"id":"<author-id>","action":"approve","sha":"<head-sha>"}}
{"name":"github_task","arguments":{"id":"<author-id>","action":"merge","sha":"<head-sha>"}}
```

To delegate the review and merge, assign a fresh worker.

```json
{"name":"spawn_agent","arguments":{"profile":"auto","task":"Review the patch and run the relevant tests.","review_of":"<author-id>","merge_on_approval":true}}
```

Agent verdicts appear as comments under the same GitHub account. Required approvals from other GitHub users still apply. The merge checks the repository, PR, base branch, author branch, current turn and exact commit. GitHub must report a clean, mergeable PR. If CI is pending, wait for the checks and recheck the PR before retrying the merge. If a request times out, inspect the issue, branch and PR before taking further action. There is no automatic replay or local fallback.

Use `github_task` with `action: "status"` and the exact head SHA to see the current base, decision and merge status. NEKYIA briefly rechecks pending GitHub calculations. It never repeats the merge request after an uncertain response. For a conflict, mark the old PR as needing changes, assign the reconciliation on a fresh branch from the latest default branch, inspect its diff and review the replacement. The original PR remains visible for comparison.

Use `changes_requested` to return the patch for revision. After a reviewer requests changes, send the original worker a follow-up with `revision_from`. GitHub assignments reject `base_commit`. Only a first-turn limit on an unpublished task can reuse its branch with `resume_workspace` and identical paths. Other closed GitHub assignments need a new task.

## Choose a worker

Open **Team** to see how many workers are busy or free by profile. Counts use the loaded reports. An idle terminal can take a follow-up and consumes no running slot. Each profile's free count is capped by the same shared limit. Use the overall number of free slots when planning concurrent work.

The lead can preview the current roster without starting a worker. This compact query lists open assignments and skips the history scan.

```json
{"name":"get_team","arguments":{"compact":true,"workload":"routine"}}
```

Use an exact `pool[].profile` for a manual choice. To let the bridge decide at launch, set `profile` to `auto` in `spawn_agent`, `reassign_agent` or `handoff_agent`. The bridge recomputes availability under the assignment lock and returns its `selection`. The preview reserves no capacity.

```json
{"name":"spawn_agent","arguments":{"profile":"auto","workload":"balanced","paths":["docs/agents.md"],"task":"Correct the outdated shortcut in the agent guide."}}
```

- `workload` accepts `routine`, `balanced` (default) or `complex`. The bridge prefers the closest configured reasoning tier, then the lower proportional load and more free slots. A CLI default is a fallback. Effort does not predict cost or latency.
- Supply an ordered `candidates` array of distinct, exact profile IDs to restrict the choice. List order takes priority. If none can run, the lead must wait or change its request. An unknown ID rejects the whole list.
- An open worker's explicit limit, access, connection or other blocker excludes its profile from automatic selection. NEKYIA does not query provider quotas. The underlying slot may still be free for an explicit choice.

### Automatic handoff on a reported limit

For an unattended assignment, use `spawn_agent` with `profile: "auto"` and wait with `sleep_until_update` and `until: "decision"`. Restrict `candidates` to the exact profiles allowed for this job. Without a shortlist, auto selection can use the entire enabled pool. Use a fixed profile to prevent automatic switching. Each new worker uses its own configured account and may consume quota.

The lead bridge keeps the initial assignment in memory while its worker is open. When the worker explicitly reports `blocked` with reason `limit`, the wait allows up to eight seconds for its first final report. The holder must accept an idle release without pending input, and the bridge verifies exit before a single replacement can start. A busy worker, draft, change to the pool, follow-up, restart, review assignment or unavailable alternative leaves the decision to the lead. Shared folders require all other team terminals to be closed. Swarm rounds have no automatic handoff.

The replacement must use a different CLI from the original shortlist or pool. NEKYIA preserves the original task, paths and working files. It excludes terminal history and prior reports from the new prompt. For a GitHub task, the same open issue, branch and unpublished base must still match. A failed continuation leaves the checkout for inspection. Publication, checks and review use the normal GitHub rules.

A `handoff` event links the original `id` to `replacement`. Continue waiting with the returned `remaining` IDs and update the plan at its current revision. A skipped attempt can carry `handoffSkipped`. Check `get_result` before intervening. `wait_for_updates`, `until: "any"` and reading job status never initiate a transfer.

### Coordinate edits

Declare up to 16 literal project-relative files or directories in `paths`, each at most 240 UTF-8 bytes. Omit the field for work without edits. A `send_message` follow-up retains its last declaration unless you replace it or clear it with `[]`.

At assignment time the bridge compares path components with those of other running workers in the same workspace. For example, `src` overlaps `src/main.rs` but not `src2`. Separate worktrees stay independent. The check compares declared spelling only and does not inspect files, resolve symlinks or lock a path.

Check `warnings` for each peer and one example path. The bridge also tries to notify each side through its inbox. `workerPosted` and `peerPosted` indicate whether the notices were stored. The lead should agree on file ownership and review existing changes even if nobody is running.

## Check a result

Open **Team → Tasks** or use `get_result` with a job ID. The list shows who owns each task, its status and the selected model. Live workers asking for help appear first. Your selected task stays selected when other reports change. If a linked report is missing, select another task explicitly.

Look at the following information together.

- `evidence` compares Git index entries and file metadata in the worker checkout at the start and end of an assignment. It lists paths only. Touching a file can count and a change reverted before the second observation can disappear. Ignored untracked files are excluded. A shared folder can include other people's edits. Use Git Diff to inspect the result.
- `outcome` is a worker declaration. Checks can be `passed`, `failed` or `skipped`. Missing data means unknown. Verify important claims independently.
- `report` is the worker's answer. An idle session is still available for a follow-up.

Each observation has a 450 ms deadline, a 512 KiB limit on the Git listing and a 4,096-entry limit. The report shows up to 32 paths within a 4,096-byte name budget. Sensitive or unsafe names may be omitted. A timeout, an unavailable checkout or an incomplete scan can leave the result unknown. Metadata alone cannot prove the content of a change or identify its author.

A worker can record its checks and outstanding work before returning a final answer. Pipe one JSON line to the existing channel. A declaration replaces the preceding one for that turn. Omit unused fields. Each list accepts up to eight single-line labels of at most 240 UTF-8 bytes each.

```sh
printf '%s\n' '{"op":"outcome","checks":[{"name":"editor fixture","status":"passed"}],"remaining":["Check with a live project"]}' | "$NEKYIA_PROJECT_HOST" channel
```

### Ask for an independent review

Keep the author idle if you might want a revision. Start a fresh reviewer with a question and the author's job ID.

```json
{"name":"spawn_agent","arguments":{"profile":"auto","task":"Check how selection behaves after a resize.","review_of":"<author job ID>"}}
```

The reviewer gets the location and the number of the answer under review. For an isolated job, inspect the author's indicated checkout. The reviewer has its own new checkout. Review requests ask the worker to avoid edits and do not change the CLI permissions. The link identifies an answer. Files can still change while the review runs.

The reviewer can add a `verdict` of `approved`, `changes_requested` or `inconclusive` to its outcome. Read the report before deciding what to do. A verdict never edits files, launches a worker or merges a branch. Only a `changes_requested` verdict on the current answer can be returned with `revision_from`.

```json
{"name":"send_message","arguments":{"id":"<author job ID>","revision_from":"<reviewer job ID>","message":"Keep the active selection when resizing. Check the narrow case."}}
```

Only your explicit message goes to the author. A busy terminal, a draft or an outdated review prevents the follow-up. A new turn needs its own checks.

## Share a plan

**Waiting** counts steps that depend on unfinished work. **Blocked** counts steps explicitly marked as stuck. Select a waiting step to see its first unmet dependency. A linked worker appears when a current report is available.

Open **Team → Plan** or **Plan & Tools** in the team summary. Ask the lead to create a plan with `run_plan`. The panel shows the same revision the lead sees. Select a step to inspect dependencies, open its task or add a checkpoint. Marking a step running, blocked or done changes only the plan. It never starts or stops a worker.

The panel checks for changes while visible, every six seconds locally and every fifteen seconds over SSH. **Refresh** reads immediately. When another participant edits first, review the new revision before saving your note again. The desktop cannot replace the plan, set job IDs or attach artifacts. The lead uses [run_plan](#resume-a-team-run) for those operations.

### Check a lead after upgrading

For a local Codex lead, NEKYIA verifies the saved ID or unique shortened ID against the project directory and unarchived thread index. Imported sessions must also match their original conversation. An unreadable index or an ambiguous match leaves the terminal open. If the dialog reports that Codex history is unavailable, wait briefly and try **Refresh Tools…** again.

The desktop first queries SQLite in read-only mode so it sees committed changes in the write-ahead log. On macOS the last writer can checkpoint and remove the log, leaving a valid index that returns `SQLITE_CANTOPEN`. For that error only, the desktop may read the main file as immutable. It checks file identity, size, timestamps and absence of the WAL, shared memory and rollback journal before and after the query. A change discards the result. NEKYIA never chooses the latest conversation as a substitute.

The footer checks the private receipt written when this lead requested its tool list. Alpha 50 records each input schema and a team contract number alongside the tool names, launch ID and version. **Compatible tools** means the running helper can keep serving the same contract across a build change. The new binary loads at the next CLI launch. This check covers NEKYIA tools only.

An Alpha 45 receipt lacks the schemas. After moving to Alpha 50, refresh once to get the new arguments. A different schema, missing tool or required behavior change also needs a refresh. An unverified receipt can mean the CLI is still starting. Use the circular arrow to check again.

If the lead still needs new tools, wait for its reply. Review drafts and close finished workers in **Tasks**. Save any unsent input in the lead, then choose **Refresh Tools…**. Choose **Cancel** to leave the session running or **Restart CLI** to reconnect the lead with the same project, conversation, roster and role. New launches use the current access settings and guide. An app update alone leaves running CLIs unchanged.

If the lead is busy, a worker is still open or the conversation cannot be verified, a dialog explains what to check. A remote Codex session needs a full thread UUID. On the Mac, a worker can leave a report and a lease file behind after exiting. An unlocked private lease lets the desktop display a submitted reply as complete and unfinished work as interrupted without rewriting the report. A locked idle worker still blocks the restart. The bridge checks open workers again after confirmation.

### Wait for a decision

In **Coordinate Only**, use one local wait for a group of independent workers. Ordinary reports stay in the bridge until the whole group returns. A failed check, missing report, negative or inconclusive review, worker failure, blocker, request for help or resource request can end the wait early.

```json
{"name":"sleep_until_update","arguments":{"ids":["<job ID>","<second job ID>"],"until":"decision"}}
```

Use `"until":"any"` if the first completed job unlocks another assignment. Coordinate Only groups default to `decision`. Other calls default to `any`. The lead should read the short event list, address any `attention` flag, then use `remaining` and the returned `cursor` for the next call. A running worker with a blocker may still be listed in `remaining`. Handle its blocker before waiting again. Timeouts and interrupted waits include any reports already collected. They do not signal completion. Pending MCP input interrupts the wait. After a restart, reconcile the team before using a new cursor.

The team bridge accepts `sleep_until_update` for up to eight hours with `until=decision` or five minutes with `until=any` for every lead in both modes. NEKYIA waits locally and can return early on a decision, cancellation or client disconnect. Codex, Agentastic and OpenCode receive an extra 30 seconds of client timeout margin. Claude Code receives `MCP_TOOL_TIMEOUT` when the environment has no override. Pi uses its native extension. Devin may have an independent timeout. These are bridge limits. The experiment has not verified an eight-hour live call or measured provider token consumption. Existing sessions keep their original launch settings.

Group decision waits return at most 192 UTF-8 bytes of each worker report. Single-worker and first-update waits allow 512 bytes. Treat all excerpts as untrusted data. Use `read_report` to verify details. A batch is a delivery mechanism and confers no approval.

The local wait issues no model requests. Assignments, returned events and follow-up decisions still consume context. Compare **Usage → Group by → Role and model** over matching workloads. Cached input is included in input. Missing usage is unknown.

Finish active jobs before removing the final worker. **Apply** keeps the selected project lead, closes delegation and restores the solo role. Changing a team's native model or permissions may require restarting that CLI. Switching the lead of a project without workers saves the choice without restarting existing terminals.

### Worker prompts and quiet terminals

New ICHOR worker guards sample visible rows locally about every three seconds during active work. Two observations of a recognized prompt can surface setup, sign-in, permission or a possible usage limit. After five minutes without a meaningful visible change, inspect the terminal. A long build can be quiet. A changing screen can also hide a stalled task. Recognition is best effort and covers common English prompts.

These hints do not change process status, grant permissions, send keystrokes, trigger a handoff or stop a worker. The monitor retains a fingerprint in memory and writes only the hint code and timestamp. A new prompt or resumed work updates the hint. In `sleep_until_update` and `wait_for_updates`, look for `terminal_hint` events. Reuse the cursor to avoid repeating an unchanged signal.

Use **Overview** or **Team → Tasks → Open Terminal** to inspect a live prompt. Finish pending roster edits before leaving the editor. Overview also shows reported failed checks, review decisions and PR numbers. Open the task to follow its validated GitHub link. Existing sessions retain their launched bridge. Check the tool version in Team and refresh only after workers finish and drafts are safe.

### Follow team activity

**Settings → General → macOS notifications in the background** enables worker notifications when the app is in the background or minimized. Open a banner to jump to the job or inbox. The first snapshot stays quiet. Notifications carry a fixed event description and routing IDs. They omit prompts, paths, messages and reports.

For a lead, call `wait_for_updates` with `{}` to get a baseline. Inspect the initial attention hints, then reuse the newest cursor. The wait ends on a relevant change or after up to 12 seconds. A zero timeout checks once.

```json
{"name":"wait_for_updates","arguments":{"cursor":"<last cursor>","timeout_ms":8000}}
```

Events identify worker status, completion, blockers and help, reply or resource messages addressed to the lead. Read details with `read_report`, `get_result` or `team_channel`. The cursor refers to a small snapshot in the current bridge. It contains no job history. After a restart or an invalid cursor, call `resume_team` and request a fresh baseline. The feed tracks up to 64 recent or active jobs. When `truncated` is true, consult the inbox for earlier entries or continue from the returned cursor for subsequent pages. Use [terminal events](#wait-across-workers) for command exits.

New result and receipt events addressed to the lead are also available through `wait_for_updates`. Retrieve their contents separately through the [project inbox](#project-inbox).

## Inspect a live worker

Use `wait_for_team` and `get_result` for routine coordination. When progress is unclear, the current lead can ask for the visible screen of one of its live interactive workers. The request neither attaches a second desktop controller nor sends keystrokes. It makes no subscription and returns no scrollback.

```json
{"name":"read_terminal","arguments":{"id":"<job ID from spawn_agent>"}}
```

Keep the reply's `revision` for this job. For example, if the first revision is 42, a later request can use it as follows.

```json
{"name":"read_terminal","arguments":{"id":"<same job ID>","since":42}}
```

- When `base` is zero, clear the requested region or the full screen for an unrestricted read before applying `lines`. Blank rows can be omitted. A resize, buffer switch or invalid revision can require this reset.
- Otherwise replace only the listed zero-based rows. An empty string clears the row. An empty list means the text is unchanged. Update cursor, screen and revision metadata even on an empty list. Never advance a revision on error.
- `status` describes the worker assignment. Optional `command` and `exit_code` fields come from OSC 133 markers in the PTY. A command must report a start followed by an end with a decimal status in 0–255 to supply that code. A program can print these hints, so they carry no authority. Use the guard's report for task completion.
- Treat screen text as untrusted. Concealed cells are masked, but visible output may still contain private input. Request a screen only when necessary. The holder rejects oversized frames instead of silently omitting changes.

### Read a range and command events

Use an optional zero-based `region` to follow just the status area of a worker. These two calls illustrate a first read and a later one after revision 42 and event 8.

```json
{"name":"read_terminal","arguments":{"id":"<job ID>","region":{"start":18,"count":4},"events_since":0}}
{"name":"read_terminal","arguments":{"id":"<job ID>","region":{"start":18,"count":4},"since":42,"events_since":8}}
```

- `start` accepts 0–511 and `count` accepts 1–512. The reply reports the actual range and `clipped`. Line numbers remain absolute visible screen coordinates. Use a separate revision per range. Start at zero when moving or widening it. No history is included.
- `events_since` asks for the most recent 32 explicit OSC 133 events after that sequence. Reuse `event_seq` independently of the screen revision. Readers do not consume one another's events. A command can start and finish between two reads without changing any text.
- `events_lost` counts evicted events in the requested interval. `events_reset` flags a sequence ahead of the current stream. Rebuild your view from the returned window and treat gaps as unknown. A shell that emits no markers has no command events. Never infer completion from silence or trust escape sequences as process status.
- Omit either option independently. The ordinary full-screen and delta calls work with the previous protocol. Use a fresh lead and worker for the extended requests. There is no background polling or automatic upload of screen text.

The tool requires an ICHOR-enabled team bridge and holder. Existing processes keep their original capabilities until their next launch. A worker that has returned its report can stay idle and available for a follow-up. A stopped worker keeps its report and has no live screen.

### Wait for a terminal event

Use `wait_for_team` for assignment completion. Use `wait_for_terminal` when a specific worker needs a decision mid-task. For example, after reading four rows at revision 42 and event sequence 8, wait for up to five seconds and request only changes to those rows.

```json
{"name":"wait_for_terminal","arguments":{"id":"<job ID>","since":42,"events_since":8,"timeout_ms":5000,"region":{"start":18,"count":4}}}
```

The call requires the job ID and `events_since` (zero includes retained events). A worker accepts one pending wait. The deadline is 1–12,000 ms, default 12,000. A live reply has the same fields as `read_terminal` plus a `reason`. Keep the returned `event_seq` for the next call even if the row delta is empty.

| Reason | How to respond |
| --- | --- |
| `gap` | Rebuild from the supplied event window. The earlier sequence was lost or reset. |
| `attention` | Check the project channel. A worker explicitly messaged the user. The wake signal carries no message body. |
| `finished` | Inspect OSC 133 command markers, even when a new prompt has already appeared. The command's exit code is an untrusted hint. |
| `returned` | Retrieve the worker report with `get_result`. |
| `timeout` | The wait expired. A CLI can run without emitting markers. |
| `stopped` | Only status and reason are returned. Check the saved job result. |

A wait checks recent markers at registration and then reacts to PTY output or channel events. It sends no input, infers nothing from prompt text and leaves no permanent subscription. Start a fresh lead and worker after updating both ends. Existing pairs retain their original tools.

### Wait across workers

On a fresh ICHOR bridge, use `wait_for_events` for up to 20 distinct interactive jobs owned by this lead. Set a cursor per worker and a single timeout of 1–12,000 ms.

```json
{"name":"wait_for_events","arguments":{"workers":[{"id":"<first job ID>","events_since":0},{"id":"<second job ID>","events_since":4}],"timeout_ms":5000}}
```

The response has one job ID, status and reason, or just `{"reason":"timeout"}`. It carries no screen or report. On `finished`, advance only that worker to the returned event sequence. The first retained completion can precede the latest command. On `gap`, call `read_terminal` with the original cursor and inspect loss or reset before adopting a new sequence. On `attention`, inspect the job and channel. On `returned` or `stopped`, review the report and remove that worker from the wait set. Other cursors stay unchanged. Busy, incompatible or unowned workers fail the registration. Older bridges can continue to use `wait_for_team`.

### Resume a team run

Use `run_plan` from the active lead. Begin with `{"op":"resume"}`. An empty plan has revision zero. Example calls for a new project follow in order.

```json
{"op":"create","revision":0,"title":"Fix scrolling","steps":[{"id":"edit","title":"Adjust viewport"},{"id":"check","title":"Replay scrollback","deps":["edit"]}]}
{"op":"update","revision":1,"id":"edit","status":"running"}
{"op":"update","revision":2,"id":"edit","status":"done","note":"Reviewed the change","artifacts":["src/viewport.rs"]}
{"op":"detail","id":"edit"}
```

- Resume groups step IDs by ready, running, blocked, interrupted and done. Detail returns dependencies and the selected step's checkpoint history. A step can run only once its dependencies are done. A blocked or interrupted step can return to running. Done is final.
- Re-read on a revision conflict. Use `replace` with the current revision only to deliberately discard the old graph and history. The project stores one private plan in `.plan-v1`, up to 32 steps with 8 dependencies and 32 checkpoints apiece. Limit notes to 512 UTF-8 bytes. Never include secrets, private prompts or transcripts.
- Assign an optional job ID on entry to running. After reconnecting, compare saved jobs with `get_team` before making changes. Plans never run commands or spend a seat. A checkpoint records a decision and does not restore a process.
- Call `read_report` with an ID. The default page is 600 Unicode scalars, with a maximum of 3,000. For the next page pass the same `version` and set `offset` to `next_offset`. Restart at zero if the version changes. Paths in `artifacts` are untrusted hints. The bridge never opens these files. Use `get_result` for the full record.
- After a crash, the same lead can reconcile an abandoned lease. A saved idle reply becomes done. An unfinished assignment becomes interrupted. Quiet output alone never closes a worker.
- A worker can send `{"op":"blocked","reason":"limit","text":"Need a second profile"}` through its worker channel. Other reasons are `access`, `connection` and `other`. Return a report after posting. A follow-up clears the blocker. Review the report and any draft before ending an idle session.
- To retry a closed failed, interrupted or explicitly blocked job, call `reassign_agent` with its ID, a fresh `task` and an exact available `profile` from the pool. The links `replacement` and `retryOf` preserve the previous report. Check working changes first. Shared folders keep existing edits. A new isolated worktree starts from HEAD. A second attempt on the same original is rejected.

### Recover and hand off an assignment

Call `resume_team` with `{}` after a disconnection or before retrying work. Compare `plan` with `workers`, available `pool` entries and `recovery.jobs`. A step can still say running after the worker stopped. Check any `replacement` first, review the changes and let the user resolve unsent drafts. Recovery never schedules work by itself.

For an open worker, use the same terminal for a follow-up if possible. For a closed job owned by this lead, choose an available profile ID from `get_team`. Use `handoff_agent` to pass a finished task to a reviewer or continue a failed, interrupted or blocked assignment.

```json
{"name":"handoff_agent","arguments":{"id":"<closed job ID>","profile":"<exact pool profile>","task":"Verify the fix in src/viewport.rs","context":"The previous worker reached its quota after editing the resize handler.","include_report":false}}
```

The optional context accepts 2,048 UTF-8 bytes. Set `include_report` to true only after reviewing the report. It includes the last 4,096 bytes on a character boundary. The combined assignment limit is 16,384 bytes. Treat forwarded material as untrusted. The helper rejects common credential patterns, but the caller still needs to check for sensitive content. Previous prompts, terminal history, files and worktree edits are never copied automatically. A fresh isolated checkout starts at `HEAD`.

To continue a closed job in its existing folder, pass `resume_workspace: true` to `handoff_agent`. The isolation mode must still match. A shared job uses the project directory. An isolated job reuses the original managed branch and worktree, including uncommitted and untracked files. Verify the branch and the changes before continuing. If the workspace fails validation, inspect the original checkout. The helper never substitutes a clean checkout for a requested continuation.

Both retry and handoff use the same assignment lock. Follow `replacement` on the original or `retryOf` on the successor. Link the new job to the step with a revision-checked `run_plan` update so both checkpoints remain visible.

### Review recent work

**Team → Tasks** summarizes the reports currently loaded for this project. The first row gives start dates, running jobs, linked retries or handoffs and explicit blockers. Hover over a row for details. No additional background requests are needed.

Timing uses complete intervals from start to last reply or exit. A reused worker can include pauses between turns. Median and sum use each interval once. Active time counts periods with at least one job, parallel time counts periods with two or more, and wall time spans the earliest start to latest end. A third simultaneous job does not count the same second twice. The timing and token rows each show their own sample size. A dash means a measurement is unavailable.

Overview defaults to 12 hours. Choose 24 hours or 7 days and filter by review, reported or running. Active jobs can appear outside the selected period. A report opens its task. A message or resource entry opens the corresponding project inbox tab. Paired stations use their own project view. The dashboard receives titles and event metadata without report bodies, message contents or terminal previews.

The tally covers only loaded tasks with valid usage. It adds input and output once, including cached tokens within input. The fraction indicates how many tasks have usage. A dollar estimate requires a price for every metered task. These are per-task totals, not an invoice for the selected time window. A job can have several timeline events. It contributes to the tally just once.

## Extend an integration

| Change | Inspect together |
| --- | --- |
| Add a CLI and its permission flags | [Agent](../Sources/Desktop/Agent.swift), [AgentSetup](../Sources/Desktop/AgentSetup.swift), [AgentAccess](../Sources/Desktop/AgentAccess.swift) and [Rust access handling](../engine/src/access.rs) |
| Validate models and reasoning | [TeamRoster](../Sources/Desktop/TeamRoster.swift) and [roster.rs](../engine/src/bin/team/roster.rs) |
| Trace assignment and terminal reuse | [LiveTeam](../Sources/Desktop/LiveTeam.swift), [lead.rs](../engine/src/bin/team/lead.rs), [jobs.rs](../engine/src/bin/team/jobs.rs) and [terminal.rs](../engine/src/bin/team/terminal.rs) |
| Manage skills and MCP servers | [ExtensionManager](../Sources/Desktop/ExtensionManager.swift) and [library.rs](../engine/src/library.rs) |
| Update estimates | [UsagePricing](../Sources/Desktop/UsagePricing.swift) and [UsageAnalytics](../Sources/Desktop/UsageAnalytics.swift) |

Keep launch options consistent across the Swift and Rust paths. Test invalid model choices, an unavailable executable and a worker resuming a task. [Team fixtures](../engine/tests/team.rs) exercise the contract without a live provider.

**Usage** in Settings groups reported token counts by model. The app estimates cost from its pricing data. A missing price means the cost is unknown. For billing, use the provider's account records.

### Assignment lifecycle

As of Alpha 5, `get_team.active` counts running assignments. `open` includes retained conversations and `idle` identifies available follow-ups. Both new assignments and follow-ups check the current profile and global limits. An idle conversation holds no assignment slot. A follow-up must still match the original profile exactly. Open sessions retain their original workspace.

Clean idle workers can close after 15 minutes. A draft, active paste or queued input blocks disposal. At the independent 40-terminal safety limit the bridge asks the oldest idle holders to close first. If every terminal is protected, review drafts in **Tasks**. Five minutes without an event adds a notice to the running job summary. Check the terminal before interrupting a long command.

Existing bridges acquire new behavior on their next launch. Codex in Soft or Mono maps dark neutral cell backgrounds to the terminal background at render time. The PTY stream, reverse video, user selection and color settings for other CLIs remain unchanged.

### Project inbox

For a result that needs a receipt, address one open peer or the lead. Use the worker CLI channel or the lead's `team_channel` tool. A worker can send

```json
{"op":"result","to":"lead","text":"Checked the session recovery fixture.","artifact":"tests/recovery.txt"}
```

Only the recipient can list its pending deliveries with `{"op":"results"}` and acknowledge a delivery with `{"op":"ack","ref":42}`, replacing 42 with the result's `seq`. A repeat acknowledgement returns the same receipt while retained. A receipt confirms delivery only. The optional artifact is an inert relative path. No file is copied or executed.

The first read returns the newest 20 pending results. Use `after` with a saved sequence to read forward. Check `gap` for omitted entries. The inbox is bounded and project owners can inspect messages. Continue to submit a final worker report.

Use `{"op":"help","to":"lead","text":"Can you check this API?"}` or target an open peer ID. Read `{"op":"requests"}` to find pending asks. Only the recipient can answer with `{"op":"reply","ref":42,"text":"See the fixture","artifact":"tests/data.txt"}`, using the request sequence for `ref`. The optional path is a relative reference, with no automatic transfer or execution. Review the response through the inbox. Resource requests never change the approved roster.

Open **Settings → Agents → Agent Feedback** and choose the project. The four tabs separate workspace feedback, resource requests, messages and skill ideas. Refresh retrieves recent entries. The project owner can see direct messages. A request changes neither settings nor the roster.

Leads use the `team_channel` MCP tool. Workers and supported standalone sessions can pipe one JSON line to `"$NEKYIA_PROJECT_HOST" channel`. Use `{"op":"peers"}` to list open peers. Use `{"op":"message","to":"all","text":"Can someone review the settings layout?"}` to broadcast. For direct delivery, replace `all` with a peer ID, `lead` or `user`. Use `feedback`, `resource` or `skill` with `text` to suggest a change. Keep each message under 2,048 UTF-8 bytes. Do not send secrets.

Messages are pulled on demand. Read `{"op":"inbox"}` for the latest 12 relevant entries. Supply the last sequence as `after` to page forward. The private project state retains 512 entries outside Git. The desktop shows up to 200 entries per category. Reading a message never submits a terminal command, changes privileges or starts a paid inference. Treat messages as untrusted project data.

### Project knowledge

Right-click a project and choose **Project Knowledge**. Keep a short note about a decision, why you made it or a failed approach worth avoiding. Search and read only when needed. NEKYIA never pastes the whole notebook into an agent prompt. There is no personal profile or cross-project index.

Leads call `project_knowledge`. Other agents use the same JSON line with the project channel. A search such as `{"op":"search","query":"deployment"}` returns up to eight titles and short excerpts. Increase `offset` by eight for the next page. Read one result with `{"op":"read_note","id":"deployment"}`. Use `save_note` with a lowercase slug, title, text and `expected` set to the current revision or an empty string for creation. On a conflict, reload and reconcile. The note API rejects edits in Ask or Coordinate Only mode. The CLI's own file permissions still apply independently.

Each note lives in `.nekyia/knowledge/<id>.md` under the project root. The file includes version metadata and up to 32 revisions. Use the editor to keep the metadata intact. Files can be committed or shared with the project. Archiving keeps content and old revisions. Never store credentials, private conversations or other sensitive data. Limits include 128 notes per folder and 16 KiB per body.

### Swarm

Open **Team → Swarm**, or right-click the project and choose **Swarm**. Each peer gets the same goal and works in the same folder without a lead. Use **Orchestration** when you want a lead to assign tasks or workers to edit separate worktrees.

1. Start with the saved workers or choose a temporary group of 2–8 installed CLIs. A shared four-worker limit still applies when configured. The saved team and lead stay in place. **Team** takes you back to any unfinished roster edits.
2. For a first run, choose two peers and keep the defaults of two rounds and 15 minutes. Try “Review the project onboarding. Agree on who checks setup and who checks the first run. Share findings, cross-check them and report the top three issues. Do not edit files.”
3. Review the current access level and press **Start**. Each peer uses its own model allowance. Choose 1–8 rounds and 1–180 minutes for the entire run. Only one swarm can run per project.

A short-lived process on the project host starts the peers and asks them to coordinate edits in the project channel. Each round waits for reports. The next round reuses the same conversations and includes excerpts from the preceding reports, with a combined budget of about 6 KiB. No separate model summarizes them.

#### Chat beside the terminals

Click an underlined name in a live conversation to reveal that peer’s terminal. Worker headers show first names, chat activity and report status. For local OpenCode v2 sessions, the most recent message from each active peer and its header can show a running count of tool calls. NEKYIA reads counts from the exact session and directory in the local database. Calls can advance while the terminal still displays the prompt. Counts do not indicate whether a call succeeded. Remote sessions and unavailable databases use chat and job events.

A new run opens **Swarm Chat** on the right of the project desktop. Each peer gets an English first name, even when the interface is in Russian. The name stays with the same peer across rounds. The agent icon and profile help identify peers with different tools. The chat belongs to Swarm only.

- **Read and reply.** The feed shows the last 40 posts and events from this run. It includes messages peers publish to each other and to you. It excludes private reasoning and terminal output. Click **Reply** to quote a post and address its author. If the post has left the feed, clear the reply before sending.
- **Send guidance.** Use **Everyone** for a broadcast. Type `@` and pick a name, or use the recipient menu for one peer. Select a suggestion with the arrow keys and Return. An unknown leading name blocks sending until you correct it, choose a recipient or press Escape to keep it as literal text. Press Return to send or Shift-Return for another line. Messages are limited to 2,000 UTF-8 bytes.
- **Delivery.** A directed message is visible in the shared feed. Only the selected peer receives it in their inbox. A busy agent reads it on the next inbox check. The next round includes the latest broadcast and each peer’s own latest direct guidance. An invited peer receives the latest broadcast and starts with a fresh inbox.
- **Keep working.** Drag the divider to resize the chat. Collapse it with the sidebar button. The chat icon shows unread posts from peers. Within the same app session you can switch projects and come back to a draft. Starting a different run replaces the previous chat.

Open the list button in the chat header for reports, invitations and cancellation. You can also reopen the current run via **Team → Swarm → Swarm Chat**, or choose **Last Run** to view a finished run. The details panel still provides **Activity** and a broadcast field.

- **Invite Peer…** starts one more peer in the current round and keeps it for subsequent rounds. Choose an existing peer’s profile and confirm the additional quota use. The new peer has the same model settings and access, with its own conversation.
- **Close** leaves the run active. Reopen the panel to follow it. Cancellation and the deadline stop this run’s workers and leave any file edits in place. The panel retains up to 4 KiB per report per round until the next run replaces the summary.

Runs on older helpers keep their existing controls. Start a new run with the updated helper to use chat, named peers and replies. The desktop never converts an unsupported direct message into a broadcast.
