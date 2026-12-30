# NEKYIA developer guide

[NEKYIA](../README.md) / **2.0.0-alpha.117** · Build 179

A project owns sessions. A desk arranges them. A terminal may appear on a desk and in its project while a single process keeps running. That distinction is useful when tracking down almost any desktop bug.

## Run the app

1. [Build and test a local copy](development.md). The welcome preview runs without opening the workspace.
2. [Start a session and arrange a desk](workspace.md). Learn which actions close a view and which stop work.
3. [Configure an agent](agents.md). Check effective access, choose a lead and follow a task into a worker terminal.
4. [Pair an iPhone](mobile.md) in Settings → Remote to browse every project and optionally create projects on the Mac.

## Trace a feature

| Question | Guide |
| --- | --- |
| What runs in each process? | [Architecture and source map](architecture.md) |
| How does a lead resume work after an interruption? | [Checkpoints, partial reports and reassignment](agents.md#resume-a-team-run) |
| How do peers share tasks and decisions? | [Swarm](agents.md#swarm), [project notes](agents.md#project-knowledge) and [the inbox](agents.md#project-inbox) |
| How can I compare terminal engines on the same PTY? | [ICHOR integration and lab](ichor.md) |
| Which workflows were tested in this build? | [Alpha 117 verification and remaining checks](verification-117.md) |
| How fast are desk switches, canvas updates and terminal input? | [Alpha 117 measurements and reproduction steps](performance.md) |
| What survives a disconnect? | [Terminals and recovery](terminal.md) |
| What does the app install on Linux? | [Remote sessions and paired stations](remote.md) |
| How does an agent show work for review? | [Canvas and MCP tools](canvas.md) |
| How can I compare Blood and TALOS builds on a Mac? | [Compiler selection and benchmarks](ichor.md#build-with-talos) |
| How do we produce and verify an update? | [Packaging and updates](alpha.md) |

## Change the project

Read the [contribution guide](../CONTRIBUTING.md) before submitting a patch. Use the [security policy](../SECURITY.md) for sensitive reports. The [changelog](../CHANGELOG.md) covers the transition to Alpha 117.

Review the [MIT License](../LICENSE) and [third-party notices](../THIRD_PARTY.md) before redistributing source or application bundles.
