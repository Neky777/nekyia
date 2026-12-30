[Developer guide](README.md) / Local development

# Build and run NEKYIA

The macOS app is a Swift package with a set of companion executables. Use the bundle script for interactive work. Running the Swift executable alone skips the helpers, the web assets and the update verification key.

## Optional local DAIMON

Set `NEKYIA_DAIMON_BIN` to the absolute path of a trusted, executable Apple silicon DAIMON binary before running `bash scripts/desktop.sh --alpha`. The build signs a copy inside the app. No account files are packaged. Without this setting, install the standalone executable as `daimon` on the Mac's search path. See [DAIMON](agents.md#daimon) for sign-in and resume behavior.

## Prerequisites

| Requirement | How to check |
| --- | --- |
| Apple silicon, macOS 26 or newer | `uname -m` should report `arm64`, then run `sw_vers -productVersion` |
| Xcode or Command Line Tools with Swift 6.2+ and the macOS SDK | `xcrun swift --version` and `xcrun --sdk macosx --show-sdk-version` |
| [ICHOR](ichor.md) and Blood 0.0.25 for the default build | Run `blood --version` or supply the compiler path in `BLOOD` |
| Rust with edition 2024 support and Cargo | `rustc --version` and `cargo --version` |
| Node.js 24 and npm for Canvas export | `node --version` and `npm --version` |
| Git, Python 3 and the system build utilities | `git --version`, `python3 --version` and `command -v patch codesign plutil` |

The alpha script packages the [locked Figma dependencies](../tools/canvas-fig/package-lock.json) with `npm ci --ignore-scripts` in a temporary directory. It caches the runtime subset outside the checkout. OpenPencil handles the Figma encoding and layout. The app launches Node only for a local export. It checks nvm's installed v24 versions, Homebrew and standard system paths. See [the Canvas guide](canvas.md#deliver-an-editable-figma-file) for a reproducible export.

Allow network access on the first build so SwiftPM and Cargo can fetch the dependencies in [Package.resolved](../Package.resolved) and [Cargo.lock](../engine/Cargo.lock). A local terminal works without an agent account, a paired station or Linux targets.

## First build

Run from the checkout root. Keep `--alpha` before `--debug`. With a fresh checkout, put the public ICHOR repository next to NEKYIA. If you already have that revision, point `ICHOR_ROOT` at its checkout. For a compatibility build without ICHOR, omit both Git commands below and use `NEKYIA_SWIFTTERM_ONLY=1 bash scripts/desktop.sh --alpha --debug`.

```sh
git clone https://github.com/Neky777/ichor.git ../ichor
git -C ../ichor checkout --detach 174973f5ce8290b71b29e5a359758dd524f9f456
swift package resolve
bash scripts/desktop.sh --alpha --debug
codesign --verify --deep --strict build/debug/NEKYIA.app
open -n build/debug/NEKYIA.app --args --preview-welcome
```

![Welcome screen in the isolated preview](media/welcome.png)

The preview exercises onboarding without opening your projects. Close it after checking the layout. For the real workspace, save edits and quit any running copy of this alpha with `⌘Q`, then run `open build/debug/NEKYIA.app`. Use the path to avoid opening another app with the same name.

The alpha uses the bundle identifier `art.nekyia.PrismStudio`. A second build using that identifier shares preferences and session references with the installed app. Use a separate macOS account when you need a completely clean profile. Avoid deleting live preferences or session sockets to troubleshoot a build.

## Choose a build

| Command | Result |
| --- | --- |
| `bash scripts/desktop.sh --alpha --debug` | Incremental app in `build/debug/NEKYIA.app` |
| `bash scripts/desktop.sh --alpha` | Optimized app in `build/release/NEKYIA.app` |
| `NEKYIA_TALOS_RC="$RC" bash scripts/desktop.sh --alpha` | [Verified TALOS archive](ichor.md#build-with-talos) in the Mac desktop and new local holders |
| `bash scripts/desktop.sh --alpha --terminal-bench` | Instrumented bundle under `build/bench/` for the selected compiler |
| `bash scripts/build.sh` | Standalone [Terminal Lab](terminal.md#terminal-lab) |
| `bash scripts/linux.sh` | Optional Linux helpers to include on the next desktop build |
| `bash scripts/alpha-release.sh` | Full [distribution package](alpha.md), including the paired station client |

The bare `desktop.sh` command targets the older Preview bundle. `--canvas` selects a separate experiment. The normal alpha includes the project canvas.

### Local signing

[desktop.sh](../scripts/desktop.sh) uses ad hoc signing by default. For repeated private releases on one Mac, [pin a local certificate](alpha.md#stable-signing-on-one-mac) for the app and its helpers. `NEKYIA_SIGN_IDENTITY` selects a specific code signing identity. The app also embeds a public key for checking local updates. On the first build, [update-sign.swift](../scripts/update-sign.swift) creates a private key at `~/Library/Application Support/art.nekyia.Release/updates.ed25519` if one is missing.

For an isolated build, set `NEKYIA_UPDATE_KEY` to an absolute path in a private directory outside the repository before building. To embed an existing 32-byte public key without accessing its private key, set `NEKYIA_UPDATE_PUBLIC_KEY` to the public key file. A development key produces a separate chain of updates. Keep release keys out of Git.

## Test a change

On a logged-in Mac, run the [desktop checks](../scripts/check-prism53.sh) against the app built from this checkout. Keep the test windows in front. The script verifies the app and team versions, signature and localizations before running the English and Russian fixtures. Each run writes screenshots and logs to its own directory under `build/qa/`. Team and Mobile use disposable data.

```sh
bash scripts/check-prism53.sh build/release/NEKYIA.app
LANGUAGES=en CHECKS="graph prism swarm mobile" REDUCED=1 bash scripts/check-prism53.sh build/release/NEKYIA.app
```

The default suite covers settings, project creation, project graphs, desktop navigation, workers, desk layout, Mobile, Swarm chat, ICHOR and Canvas. To exercise the graph with a local source tree, set `GRAPH_ROOT` to a disposable checkout and select `CHECKS=graph`. Select `CHECKS=workers` for the worker test alone. The [SSH fixture](remote.md) requires a separate disposable host.

Select `CHECKS=art` to exercise native keyboard input, editing, cropping and version switching in Canvas. The packaged CLI creates a standalone HTML preview and two editable versions in a temporary workspace. To use your own samples, set both `ART_SAMPLE` to the HTML file and `ART_PAIR` to the JSON array of two grouped cards. The first card needs a range control that accepts 30.

Start with the target that owns the behavior. These examples use test fixtures and require no live agent subscription.

```sh
swift test --disable-automatic-resolution -j 3 --filter AlphaTests
cargo test --locked --manifest-path engine/Cargo.toml --test session
```

The regular Cargo defaults exercise the compatibility parser. To run the same session and team fixtures with ICHOR, build the target archive first. Set `ICHOR_LIB_DIR` to the directory containing `libichor.a` for the host CPU.

```sh
make -C ../ichor library
ICHOR_LIB_DIR="$PWD/../ichor/build" cargo test --manifest-path engine/Cargo.toml --locked \
  --no-default-features --features ichor --bin nekyia-session --bin nekyia-team --test session --test team
```

For the bundled Mac app, run the isolated worker check on a visible desktop. It launches fixture CLIs, hides and restores a worker with a draft, changes renderers and checks layout and focus with five workers. The lifecycle check uses a temporary bundle identifier to verify that a process survives relaunch.

```sh
app="build/release/NEKYIA.app"
"$app/Contents/MacOS/NekyiaDesktop" --check-ichor
"$app/Contents/MacOS/NekyiaDesktop" --check-prism --workers-only
bash scripts/check-lifecycle.sh "$app"
```

| Change | Useful check |
| --- | --- |
| [Swarm Chat](agents.md#swarm) | `NEKYIA_CHECK_SWARM_CHAT=1 NEKYIA_CHECK_LANGUAGE=en "$app/Contents/MacOS/NekyiaDesktop" --check-prism "$(mktemp -d)"` checks recipient selection, quoted replies, unread messages, drafts and project switching on sample data. Use `ru` for Russian. |
| Welcome flow | `swift test --disable-automatic-resolution --filter welcomeOnlyOnFreshProfile` |
| Packaged Welcome and Overview with Playwright WebKit installed | `node scripts/check-first-run.cjs build/release/NEKYIA.app` (offline, simulated app bridge) |
| Servers and saved shortcuts | `bash scripts/settings-preview.sh --check` exercises the picker, manual entry, login form and folder navigation with local fixtures |
| SSH helper prompt handling | `cat scripts/server-askpass.swift Tests/DesktopTests/ServerLoginTests.swift \| swift -DASKPASS_TEST -` |
| Linux folder enumeration | `cargo test --locked --manifest-path engine/Cargo.toml --test folders` |
| Canvas storage | `swift test --disable-automatic-resolution --filter artStore` |
| Worker launch and limits | `cargo test --locked --manifest-path engine/Cargo.toml --test team` |
| Canvas tool requests and document validation | `cargo test --locked --manifest-path engine/Cargo.toml --bin nekyia-canvas --test canvas` |
| Editable Figma output | `cd tools/canvas-fig && npm ci --ignore-scripts && npm test` |
| Canvas UI with Playwright WebKit installed | `node scripts/check-art-library.cjs && node scripts/check-art-document.cjs` |

For changes that cross module boundaries, run `swift test --disable-automatic-resolution` and `cargo test --locked --manifest-path engine/Cargo.toml`. Find fixtures in [DesktopTests](../Tests/DesktopTests), [LabTests](../Tests/LabTests) and [engine/tests](../engine/tests).

### Server and drag checks

Run the desktop with `--check-prism` and `--check-prism41` in sequence on a logged-in Mac. Keep each test window in front. Both exercise a small movement before the third contact arrives. Check the actual trackpad separately with three-finger drag enabled in macOS and in NEKYIA. Verify text selection with an ordinary drag, swaps at the center, splits at edges and Escape cancellation.

The optional [SSH desktop check](../Sources/Desktop/RemoteCheck.swift) takes `--check-remote /absolute/path/to/ssh_config`. Use a disposable Linux VM with an alias named `nky-lab`, a pinned host key, a key-only test login, a writable `/home/test/test-work`, the bundled Syzygy PNG at `/mnt/data/check.png` and an HTTP fixture returning `loopback guest` on guest loopback port 4173. It installs the Linux helpers in the test account, lists directories, launches a shell, reattaches it and checks file transfer and port forwarding. Discard the VM afterward. The default test suites never require a personal SSH host.

## Common build failures

| Symptom | Next step |
| --- | --- |
| SwiftPM says automatic resolution is disabled | Run `swift package resolve` from the repository root. Check the selected toolchain with `xcode-select -p`. |
| The terminal patch fails to apply | Check the SwiftTerm pin and [source preparation](../Plugins/TerminalSources/prepare.sh). Change the patch in the repository, then regenerate the build. |
| The app opens with missing helpers | Rebuild the app bundle. Check `build/debug/NEKYIA.app/Contents/MacOS` for `nekyia-session`. |
| The bundle script reports a Linux checksum error | Regenerate both helper sets with [the Linux build](remote.md). An incomplete `build/Linux` directory triggers verification. |
| Packaging stops at `prism-workspace` | The distribution script requires a [matched station pair](alpha.md#stage-the-station-client). Local app development can use the debug build. |
