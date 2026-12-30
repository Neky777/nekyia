[Developer guide](README.md) / Releases

# Packaging and updates

**NEKYIA 2.0.0-alpha.117** uses build **179** and bundle ID `art.nekyia.PrismStudio`. Use [the local build](development.md) for everyday development. The standard desktop build includes the pinned [ICHOR library](ichor.md). The distribution pipeline also requires both Linux helper sets and a compatible station pair.

Alpha 117 includes [ICHOR 0.13](ichor.md#terminal-updates-in-013). Check the ICHOR compiler in **About NEKYIA** and the support report. [TALOS builds](ichor.md#build-with-talos) apply to the Mac only. When packaging a prebuilt app, use the same compiler environment as the build. The packaging script rejects mismatches. The attach protocol and station modules stay unchanged. Rebuild both bundled Linux helper sets with the pinned ICHOR core. Existing sessions retain their running helpers.

Alpha 67 added Canvas tools. New sessions load the updated catalog. Existing terminals can use the bundled `"$NEKYIA_CANVAS_HOST" document` command with JSON input. A local Node.js 24 installation is needed for .fig export. The packaged app includes its JavaScript dependencies.

New leads use contract 3 for project checks and GitHub review tracking. Existing leads keep their current tools after an update. Contract 2 appears as outdated even when the tool names match. To update a running lead, first save drafts, let it finish replying and close its workers. Then choose **Team → Plan → Refresh Tools… → Restart CLI**. Later [compatible updates](agents.md#check-a-lead-after-upgrading) can leave that process running.

## Check the iPhone companion

Follow the [mobile setup and test checklist](mobile.md). The desktop ships the web client in its own bundle. No station or website deployment is required.

## Install an alpha

The public Alpha 115 disk image is an experimental test on Apple silicon, macOS 26 or later. The app is locally signed without an Apple Developer ID or notarization. macOS may block it. Verify the downloaded disk image with `shasum -a 256` and compare the result to the download page. See [Apple’s guidance on opening apps](https://support.apple.com/en-us/102445). Keep system protections enabled.

Start with a disposable folder. Homebrew is optional. Choose **Open folder in terminal…** to try zsh, or choose a detected CLI. The first-run list also recognizes installed Agentastic and Devin. **Settings → Agents** manages the selected device.

**NEKYIA → Send Feedback…** opens the [public feedback forms](https://github.com/Neky777/nekyia-feedback/issues/new/choose) after confirmation. Review any reports and screenshots yourself. No diagnostics are attached automatically. Send vulnerabilities through [private reporting](../SECURITY.md).

The Horizon disk image opens in Finder with two items. Drag NEKYIA onto Applications. The [bilingual quick start](Alpha-Readme.txt) stays in this repository.

Copy the app to a writable Applications folder before opening it. If another NEKYIA is installed system-wide, `~/Applications/NEKYIA.app` can keep the two bundles separate. Open the intended app by its full path. Back up the old bundle and settings before migrating from Prism. Live agents can still reference the former application path.

To install a local update, save any unsaved work and choose **NEKYIA → Install Update…**. If the app is on a read-only disk or its folder is not writable, the app explains where to move it before opening the picker. Select a signed `.nekyiaupdate` file. The updater checks the package signature, application signature, bundle identity, update key and build number. The candidate must have a higher build number. You can cancel slow verification. Confirm the restart when ready. Browser tabs close during restart.

The relaunch helper keeps the previous bundle under Backups in Application Support and attempts to restore it if opening the replacement fails. The package path is implemented by [AlphaRelease.swift](../Sources/Desktop/AlphaRelease.swift), [UpdatePackage.swift](../Sources/Desktop/UpdatePackage.swift) and [alpha-relaunch.swift](../scripts/alpha-relaunch.swift).

An app update leaves existing workers and other CLI sessions running. Before refreshing the lead’s tools, save any draft.

## Stage the station client

The paired Rust workspace is a separate input. Its sources and compiled station binaries are outside this repository. Obtain the matching pair from the station maintainer. Given its `target` directory, [stage-station.sh](../scripts/stage-station.sh) expects both of these files.

```text
target/
  release/prism-workspace
  x86_64-unknown-linux-musl/release/prism-workspace
```

```sh
bash scripts/stage-station.sh /absolute/path/to/paired/target
```

The script copies the macOS client into `build/Station` and records the Linux module's SHA-256 digest beside it. The station must have the corresponding module available. The script does not contact a station.

## Create a local distribution

[The installer builder](../scripts/installer.sh) renders [Horizon](../scripts/installer/Horizon.swift) at 1× and 2× and combines both scales into one TIFF. Finder owns the icons and file labels. The build writes the window layout into the image without scripting Finder or changing its preferences.

Packaging uses Python 3.9+ with `uv` or `venv` and pip. The first packaging run installs [pinned wheels](../scripts/installer/requirements.txt) into `build/installer-env`. These tools are only used on the build Mac. The script remounts the compressed image read-only and checks both visible items, their positions, the Applications link, the background and the app signature.

Start with [the macOS toolchain](development.md) and [both Linux musl targets](remote.md#build-the-ssh-helpers). Use the intended signing key. A build that embeds a different key cannot update installations using the previous key.

```sh
swift package resolve
bash scripts/alpha-release.sh
(cd build/distribution/local && shasum -a 256 -c SHA256SUMS)
```

The [release script](../scripts/alpha-release.sh) rebuilds the Linux helpers, assembles the release app and checks required executables and metadata. It produces a DMG, a signed update and `SHA256SUMS` under `build/distribution/local/`. Pass `--package-only` to reuse an existing complete release bundle with matching artifacts.

The following check copies the previous installation into a temporary directory, verifies the new update against the old app’s key, checks rejection of damaged data and a repeat install, then swaps back. Omit the last argument to simulate a previous build. The check leaves the installed app alone.

```sh
swiftc Sources/Desktop/UpdatePackage.swift scripts/check-update.swift -o build/check-update
build/check-update build/distribution/local/NEKYIA-2.0.0-alpha.117.nekyiaupdate build/release/NEKYIA.app "$HOME/Applications/NEKYIA.app"
```

## Stable signing on one Mac

A private release can use the same certificate across rebuilds. This helps macOS [identify an updated app](https://developer.apple.com/forums/thread/678819) when it checks a folder permission. The user still approves access. A running terminal keeps the identity of the helper that started it, even if the old app moves to Backups. Finish work and save drafts before restarting that CLI. Reopening the desktop alone keeps those processes alive.

Use a dedicated code signing identity in your user keychain. Copy only its 40-character certificate fingerprint from `security find-identity -p codesigning` into the following file, with one line and no separators.

```text
~/Library/Application Support/art.nekyia.PrismStudio/LocalSigning/identity.sha1
```

Keep the directory private to your user. The fingerprint selects an identity for `codesign`. Private keys stay in Keychain. No change to system trust or Full Disk Access is required. This setting covers the release app and its Mac helpers. The build stops if the directory exists but its fingerprint is missing or malformed, or if signing fails. Packaging checks the selected certificate on the app and each Mac executable. Keep this configuration across updates.

An explicit `NEKYIA_SIGN_IDENTITY` takes priority. Use `-` only for an intentional ad hoc build. Preview, debug, benchmark and Canvas-only builds ignore the local fingerprint. Check the policy with `bash scripts/check-desktop-signing.sh`. The separate update key still authenticates the update archive.

## Signing for distribution

Run `bash scripts/alpha-release.sh --preflight` before preparing an external build. This checks the selected Developer ID Application identity, presence of the notary profile setting, local Apple tools and update key. If `NEKYIA_UPDATE_PUBLIC_KEY` is set, the public key must match. The check does not build, upload, create a key or authenticate with Apple. A successful check does not prove notarization.

App signing and update signing are separate. Retain the same private Ed25519 update key between compatible releases and keep its backup outside the checkout. [Local signing](development.md#local-signing) documents the key paths. Rotating the update key requires a manual installation of a new trusted app.

The explicit `--public` mode of `alpha-release.sh` requires a Developer ID Application identity in `NEKYIA_SIGN_IDENTITY`, a keychain notary profile in `NEKYIA_NOTARY_PROFILE` and the matching update key. It submits the app and DMG to Apple's notary service, staples tickets and checks Gatekeeper. Artifacts go to `build/distribution/public/`. Publishing a release is a separate action.

## Before handing out a build

- Set the desktop alpha and build numbers in [alpha-version.sh](../scripts/alpha-version.sh) and update the [changelog](../CHANGELOG.md). Both packaging scripts read those numbers. The DMG volume name also uses the desktop alpha number. The packager rejects stale Welcome and Overview pages. It checks the bundled MIT license, dependency notices, fonts and the ICHOR notices against the selected sources.
- Match `NEKYIATeamRelease` to the catalog version in [nekyia-team.rs](../engine/src/bin/nekyia-team.rs). The Alpha 117 desktop bundles the Alpha 117 catalog for macOS and Linux. Use matching helpers on a remote host before assigning Agentastic there. Increase `TEAM_CONTRACT` for a required bridge behavior change that keeps the same tool schemas.
- Test the packaged app on a clean profile. Check welcome, **Ask**, opening a project, closing Git Diff and reconnecting a live shell.
- Verify an update from the previous build using the same key. Check the image in Finder and verify both checksums.
- Use **Export Diagnostics…** to inspect versions, system information, counts and installed modules. The local JSON includes the worker catalog, update location status, default renderer and ICHOR recovery flag when available. It omits paths, project names, conversations and logs. Review the file before sharing it.
