# NEKYIA Mobile

The companion is a mobile web app served by the running Mac. It works in Safari and can be added to the iPhone Home Screen. Keep the Mac awake, NEKYIA running and both devices online in the same Tailscale network. A remote project still goes through its existing desktop connection.

## Pair an iPhone

1. Open **Settings → Remote** on the Mac. **File → NEKYIA Mobile…** opens the same page. Check the workspace for sensitive projects, output and reports. A paired phone can view every project, including projects added later.
2. Leave both options off for viewing only. **Send messages to agents and edit plans** allows those actions across the workspace. **Create new projects and start their agents** is independent. Check the destination folder shown underneath before enabling creation.
3. Click **Connect iPhone**. Scan the QR code with the iPhone camera and confirm in Safari. Alternatively, copy the base address and enter the eight digits displayed on the Mac. Keep the code and QR private.
4. For notifications, use **Share → Add to Home Screen** in Safari **before pairing**. Launch NEKYIA from its icon and enter the code there. Tap the bell and allow alerts. Safari and the installed web app can have different browser storage. If you already paired Safari, disconnect and pair the installed app with a fresh code.

The code and QR expire together after two minutes or five incorrect attempts. Closing Settings before pairing cancels setup. Once connected you can close Settings. Choose **Settings → Remote → Revoke access** or use the exit button on the phone to end access. To change permissions, revoke and pair again. The share also expires 12 hours after setup, when the desktop quits or when it switches between real and example workspaces. Relaunching the desktop does not re-enable sharing.

## Browse and create projects

**Projects** opens after pairing or reloading. The list follows the Mac sidebar order. Search by name or host. The two numbers count live terminals and total sessions. A project with no running terminals still has Team and Plan views. Opening the list does not launch sessions or connect to a server. Use the back arrow to switch projects without moving the Mac user away from their desk.

Tap **New Project**, enter a folder name, choose an available agent or shell and tap **Create Project**. If creation is off, the phone shows where to enable it on the Mac. NEKYIA creates one local directory under the parent approved at pairing, tries to initialize Git on main and adds the project to the Mac sidebar. It opens the first terminal in the background. No GitHub repository or remote directory is created. Use **Settings → Servers** on the Mac to manage SSH hosts.

Names must be single, visible folder names. An existing folder, a symlink or a replaced parent is rejected. Each pairing remembers accepted request IDs until it ends. Repeating the latest request with the same folder and agent reuses its result. Reusing an older ID or changing its details cannot start another project. If contact is lost during creation, check the project list and destination folder before retrying. A folder already created on disk can remain if the operation is interrupted.

## What is shared

- **Terminals** lists all sessions in the selected project and marks inactive ones. The phone polls the live screen as plain text while visible. Switch panes with the selector and toggle line wrapping. Each pane keeps its own unsent draft in page memory. Open an inactive session on the Mac to see its screen on the phone. Screens can include sensitive output. ICHOR exposes text without styling or concealment attributes. There is no historical scrollback transfer or terminal emulation on the phone.
- **Writing** allows one line (up to 4,096 UTF-16 units) and Return through the existing session channel. A prompt must be recognized and idle. Shell panes, unrecognized prompts, approval dialogs and local edits can prevent sending. This is a screen-based check. An agent can still act with its normal project permissions. Check the target before sending. If the acknowledgement is lost, inspect the terminal before trying again.
- **Team** shows recent worker states and excerpts from up to 40 reports for the selected project. Reports can include code or paths. The phone does not create workers, stop processes or change agent permissions.
- **Plan** loads the current plan through the Mac project channel while this tab is open. If writing is enabled, tap a transition and confirm. The desktop checks the revision, dependencies and checkpoint limit again. A concurrent edit requires a refresh.
- **Alerts** use [Web Push on the iPhone Home Screen](https://webkit.org/blog/13878/web-push-for-web-apps-on-ios-and-ipados/). Across the workspace, a waiting agent, a reply or a worker leaving the running state can trigger a generic notification. Events close together are coalesced. Apple receives an encrypted generic payload with no terminal text, project name or report. Delivery requires notification permission, an active share and network connectivity. Re-enable alerts after pairing again.

## Implementation

The app binds a temporary IPv4 loopback port and starts a foreground [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) proxy on HTTPS port 9443. The Mac needs a logged-in Tailscale CLI, a certificate-capable machine name and permission to use Serve. The phone needs tailnet access to that port. If port 9443 is occupied, the connection fails without replacing the route. The app leaves existing port 443 settings alone and never requests Funnel. Reserve this HTTPS origin for NEKYIA while using the companion.

The QR secret travels in the URL fragment. The client strips the fragment, generates a non-exportable P-256 signing key and saves the key pair in IndexedDB. One public key may pair per share. API requests are bound to the exact origin, signed over the body and checked against a rotating nonce. Writes are never replayed automatically. A send also references the last visible pane and screen ticket. The Mac retains pairing and push state in memory. Responses use no-store and the service worker has no fetch handler. Disconnect ends future access. It cannot erase content a device has already received.

The client assets are in [Resources/Mobile](../Resources/Mobile). Packaging uses the existing silver mark and checks every shipped asset. [MobileShare](../Sources/Desktop/MobileShare.swift) owns the connection. [MobileWorkspace](../Sources/Desktop/MobileWorkspace.swift) binds requests and screen tickets to a project. [MobileProjects](../Sources/Desktop/MobileProjects.swift) validates new folders and the first agent. [MobileGate](../Sources/Desktop/MobileGate.swift), [MobileServe](../Sources/Desktop/MobileServe.swift) and [MobileHTTP](../Sources/Desktop/MobileHTTP.swift) own pairing, the private route and HTTP parsing. [MobilePush](../Sources/Desktop/MobilePush.swift) only sends to the Apple Web Push host.

## Verification

Run `swift test --disable-automatic-resolution --filter '[Mm]obile'` for isolated fixtures. The HTTP tests use loopback, Serve uses a fake CLI and the push suite intercepts requests. The packaged `--check-prism` test reads live demo panes and verifies process identity, size and focus.

Run `node scripts/check-mobile.cjs build/release/NEKYIA.app` with Playwright and WebKit installed. It loads the packaged client at 390 and 320 CSS pixels with a fresh browser profile. All requests go to an in-memory fixture, including pairing. It checks inactive and remote projects, draft isolation, a delayed send, two lost creation replies and a page reload. Check real pairing and push notifications on a phone separately.

Pass `--mobile-only` as the final argument to `--check-prism` to test project switching and background creation in the isolated demo workspace.

Before wider distribution, pair a physical iPhone with a disposable workspace. Check both QR and Home Screen setup, keyboard sizing, reconnect after backgrounding, an idle prompt and a Mac-side draft. Search for an inactive project and check that switching never exposes the previous screen or draft. Test creation with each permission combination. Confirm the first agent starts without a desktop focus change. Change a plan step on the Mac before confirming on the phone and check for a conflict. Verify an alert with the phone locked. Disconnect and confirm that reopening the web app requires a new pairing.
