# License and third-party notices

NEKYIA's original code is available under the [MIT License](LICENSE).
Keep its copyright and permission notice with copies or substantial portions.
The items below retain their own licenses. Product names and logos identify
their respective owners. No affiliation, endorsement or trademark rights are
implied.

## Code and assets in the source tree

- The [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) integration uses
  version 1.99.6. The build plugin applies local changes in
  [motion.patch](Plugins/TerminalSources/motion.patch) to a generated copy.
  See the [SwiftTerm MIT notice](notices/SwiftTerm-LICENSE.txt).
- The Codex, Pi, OpenCode, Antigravity, Claude and Cursor SVGs in
  [Agents](Resources/PrismIcons/Agents) use artwork from
  [Lobe Icons](https://github.com/lobehub/lobe-icons).
  Retain the [LobeHub MIT notice](Resources/PrismIcons/Agents/LICENSE-LobeHub).
  The Devin and Agentastic placeholders use locally drawn initials.
- The [Inter](https://github.com/rsms/inter) fonts in Resources/CanvasFonts
  are distributed with the [SIL Open Font License 1.1](Resources/CanvasFonts/Inter-OFL.txt).

## Components added when building

- The Rust helpers use the crates pinned in [Cargo.lock](engine/Cargo.lock).
  Their [runtime notices](engine/NOTICES.txt) ship as Session-NOTICES.txt.
- The default terminal engine, [ICHOR](https://github.com/Neky777/ichor),
  is a separate Apache-2.0 project. The desktop build copies its LICENSE,
  NOTICE, artwork terms and Blood toolchain notices into Resources/ICHOR.
  [TALOS](https://github.com/Neky777/talos) is an optional, separately
  licensed compiler. See [the build guide](docs/ichor.md).
- Swift Package Manager resolves the dependency graph in
  [Package.resolved](Package.resolved). The Mac bundle includes the
  SwiftTerm license alongside the NEKYIA license.
- Canvas export uses [OpenPencil](https://github.com/open-pencil/open-pencil)
  and other npm packages pinned in the [exporter lockfile](tools/canvas-fig/package-lock.json).
  The packaging script preserves license and notice files in the exported
  CanvasFig/node_modules tree. Keep those files when redistributing it.

The source archive excludes downloaded dependency trees, provider CLIs,
signing keys and compiled binaries. Check the license of each additional
component you choose to bundle in your own distribution.
