# Contributing to NEKYIA

Start with [local development](docs/development.md) and the [architecture map](docs/architecture.md). You can exercise the shell, layout and welcome screen without a paid model or a live server.

## Report a bug

Use the [bug report form](https://github.com/Neky777/nekyia-feedback/issues/new?template=bug.yml). Include the build, macOS version, whether the project is local, SSH or paired, and the smallest sequence that reproduces the problem. For terminal issues, mention the active CLI, the pane with keyboard focus and whether the same thing happens in zsh.

For example, “In a local project, pin a zsh terminal, split the desk, quit with ⌘Q and reopen. The shell PID is unchanged but the cursor appears one row too high.” This distinguishes a display problem from session loss.

Use a throwaway project for captures. Remove private paths, prompts, credentials and customer data. **Export Diagnostics…** saves a local report that you can review before attaching it. Send sensitive findings through the [private reporting process](SECURITY.md).

## Make a change

By submitting a patch you agree to license your original contributions under the [MIT License](LICENSE). Submit only work you have permission to share. For third-party code or artwork, include the source, license and required notices in [THIRD_PARTY.md](THIRD_PARTY.md).

1. Fork the repository and branch from the current `main`. A small branch that changes one behavior is easier to review.
2. Reproduce the original behavior with a fixture or a disposable project. Check the matching Swift and Rust paths if the feature crosses a process boundary.
3. Edit the source of truth. For terminal integration, update the [build plugin](Plugins/TerminalSources) or [LabTerm](Sources/LabTerm). SwiftPM regenerates copies under `.build`.
4. For visible UI changes, check both English and Russian, narrow panes, focus after dismissal and keyboard navigation. Keep user-facing copy consistent with [PrismLanguage.swift](Sources/Desktop/PrismLanguage.swift).
5. Run the [relevant checks](docs/development.md#test-a-change) and update the guide if the workflow changes.

## Pick a useful test

| If you change… | Demonstrate… |
| --- | --- |
| Session lifecycle | A live shell keeps its identity through detach and resize. Explicit stop terminates it. |
| Agent launch | The chosen executable, arguments and access mode reach the fake CLI. Invalid choices fail clearly. |
| Team scheduling | A busy roster respects its limit and one cancelled job leaves unrelated workers alone. |
| File editing | A concurrent write is detected before saving. An unavailable station cannot fall through to a local path. |
| Canvas | A revision keeps its parent intact. The result can be viewed at the requested size. |
| Packaging | A complete bundle contains the required helpers and rejects an incompatible update in a temporary copy. |

Use temporary homes, local fixtures and fake CLIs for automated tests. Keep live provider, remote connection and distribution checks opt-in. Document any real systems a manual check touches.

## Open a pull request

Summarize the observed problem and the behavior after the change. List the checks you ran and any part you could only simulate. Include a short clip or screenshot for visual changes when it helps. Call out changes to saved workspace data, session framing, permissions, update keys or dependencies.

Before pushing, inspect `git diff --cached --stat` and `git diff --cached --check`. Keep generated apps, signing material, personal settings, private captures and diagnostic dumps out of commits.
