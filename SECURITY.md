# Security reports

Use [private vulnerability reporting](https://github.com/Neky777/nekyia-feedback/security/advisories/new) on GitHub. Keep sensitive findings out of public issues, pull requests, commit messages and shared screenshots.

## What helps us reproduce a report

- The app version and build, macOS version and project type.
- The smallest example using a disposable project and synthetic data.
- The expected boundary and the observed effect, such as a tool reaching a different project's files.
- Which CLI, access mode and role were active, and whether any action required confirmation.

Exclude credentials, signing keys, private prompts, raw terminal logs, SSH configuration and full environment dumps. Review diagnostic JSON locally before sharing. If a credential has been exposed, revoke or rotate it through its issuer.

## Boundaries worth checking

- **Launch permissions** are specific to each CLI. Review [Agent Access](docs/agents.md#access-at-launch), the assigned team role and the tools available through MCP.
- **Remote projects** must resolve to the intended host and checkout. Keep test fixtures separate from real workspaces.
- **Canvas content** can contain authored HTML. Report unexpected access across the renderer, the desktop bridge or projects.
- **Updates** require a matching public key and a newer build. Keep release signing material outside the repository. [Release guide](docs/alpha.md)

The current target for fixes is the alpha on `main`. For behavior seen in Preview or Prism, include the original build and whether it still reproduces on the current alpha.
