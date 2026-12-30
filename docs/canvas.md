[Developer guide](README.md) / Canvas

# Design with an agent

The canvas belongs to a project. A connected agent can publish a version while the canvas is closed. You can keep working in the terminal, open the canvas to inspect the result and leave the conversation running beside it.

![Three variations of a mark on the project canvas beside a Codex terminal](media/canvas.png)

*Illustrated review session. Each design can keep its own source and revision history.*

## Manage boards and versions

Open the project canvas with **⌥⌘C**. Use **New → New board** for a separate direction. The board switcher appears once a second board exists. Deleting a secondary board moves its works to Main. New revisions follow their parent. An incoming work leaves the camera in place. Select **New** with the count and arrow to focus an unread result.

- Open a card’s **•••** menu to rename, pin, move or trash it. Hold Shift or Command while clicking to select several. Pin a version to keep it on the board alongside later work.
- In **Works**, search by title or use **Version history** on a revised work. Open a design to edit it. Saving creates a new version. **•••** in the editor gives access to the saved source and agent handoff.
- If you have unsaved edits, selecting another version asks for confirmation. Select that same version again to discard the edits, or choose **Save version** to keep them. Switching to a different version or choosing **Back** starts a separate confirmation.
- With the board focused, Delete moves selected cards to Trash. Use Undo or **⌘Z** in the same open canvas, or visit **Works → Trash** to restore cards later. Names, placement and trash status belong to the desktop layout. The agent’s immutable card files remain on disk and accessible through the canvas tools.
- Browse static HTML previews. Click one to send keyboard input to it. Escape returns input to the terminal. Selecting two works and choosing **Compare** runs the pair side by side. A review draft and its verdict belong to the reviewed version. Reference notes are separate.
- Re-adding a local folder removed from the project list in Alpha 57 can restore its artwork if the folder identity still matches. Sessions retain their own identities. A different directory at the same path does not inherit the archived artwork.

## Deliver an editable Figma file

Choose **New → Figma document** or ask the agent to use `canvas_document`. Save a version and double-click its title on the canvas. Select a page, width, state, theme and language where available. Click a control in the preview to exercise its state change. The sidebar follows that change and shows the rendered size and any layout warnings.

1. Choose a layer to change text, type size, fill, opacity or path data. A field marked with a dollar sign changes the shared value for that theme or language. A property with a mobile or state override edits that override. Save the result as a new version before export.
2. Open the saved version. Under **Figma**, choose **Current frame**, **All states**, **All widths and states**, or **All pages and widths** for a multi-page document. The last option includes every state. The active theme and language apply to these selections. Check the frame count, choose **Export .fig** and select a destination.
3. Import the local file into Figma when you are ready to share it. In the editor, expand a frame and select the text, vector paths or image fills. Select an instance to find its master on the Components page. Verify line breaks, font availability and mask boundaries at delivery size.

Export runs locally with Node.js 24. No Figma account or API key is used by the exporter. Figma receives the file only when you import it. The app keeps the originals even if an export fails.

**What transfers.** The document describes layout and layers explicitly. A button can change the scene in Canvas. Figma receives the chosen states as separate editable frames, with no prototype wiring. An arbitrary HTML, WebGL or flat scene card has no corresponding document tree. Keep the working prototype and create its editable companion alongside it. A raster image stays an image fill. Text inside a photograph stays in its pixels.

### Agent workflow

Call `canvas_document` with `{}` for a complete starter request and schema summary. The first publish takes `title`, `document` and optionally `target`, `height` and `parent`. Use [Phase Shift](../tools/canvas-fig/phase-shift.mjs) as a runnable example.

| Field | Meaning |
| --- | --- |
| `v`, `pages` | Version 1. Each page has an ID, a name and a root frame. Give layers stable IDs unique to the page or component. Start with an ASCII letter and use letters, digits, underscores or dashes, up to 64 characters. |
| `children`, `layout` | Nested frames use `column` or `row` for Auto Layout and `free` for fixed positions. Set gap, padding, alignment, justification and dimensions. Frames, text and instances can hug their contents. Use `clip: true` to clip at frame bounds. |
| `mask`, `opacity` | The first child of a fixed-size free frame can be a rectangle, ellipse or SVG path with `mask: true` and numeric dimensions. Following siblings form the masked content. Nest frames to isolate masks. Set opacity from 0 to 1 on the layer or whole frame. |
| `components`, `themes`, `locales` | Instantiate a named component frame using an `instance` layer. Use `$ink` for a fill token or `$headline` for a text token. Define the token in every relevant dictionary. Export resolves tokens for each target. |
| `widths`, `breakpoint`, `states` | Declare up to 12 widths from 320 to 2400 px and up to 16 named states. A node's `mobile` overrides apply at or below the breakpoint (600 by default), followed by overrides from its `states` object. Set `toState` to make a click change the state. |
| `assets` | Use base64 data URLs for PNG, JPEG or WebP images and TTF or OTF fonts. Image layers reference an asset and use cover or contain. A path has SVG `d` data and an optional `viewBox`. |
| `target` | An object with `page`, `width`, `theme`, `locale` and `state`. Unspecified fields inherit the saved target. |

Inter is the default. Canvas includes Latin and Cyrillic Inter subsets under the [Open Font License](../Resources/CanvasFonts/Inter-OFL.txt). The exporter can also use local Arial or a supplied font with matching family and weight. Make sure the recipient has access to custom fonts in Figma. A complete published card, including the viewer and encoded assets, must fit within 5 MiB. Document expansion is limited to 4,096 nodes and depth 24.

Use `canvas_inspect` to read the tree with asset sizes. For parallel work, give each worker the same base ID. Call `canvas_patch` with the following arguments, substituting the real ID.

```json
{"id":"BASE_ID","changes":[{"page":"index","id":"name","set":{"fontSize":132}}]}
```

Use a `component` key in place of `page` for a master. Call `canvas_merge` with `{"id":"BASE_ID","branches":["FIRST_ID","SECOND_ID"]}` for two to eight distinct direct children. Incompatible edits produce an error identifying the conflict before a new card is published. Compare the branches with `canvas_compare` and ask the lead to resolve the affected field. Use `canvas_check` for up to six targets at a time and `canvas_view` with a target to review the actual render.

### Reproduce the four-frame export

From the checkout root after a debug build, run the following in a subshell. This uses a private scratch directory. The `fig` command writes binary data to stdout. Omitting `targets` expands all states of the chosen page and width. Use an explicit array for one specific state or a mix of up to 32 distinct targets.

```sh
(
  set -e
  export NEKYIA_CANVAS_DIR="$(mktemp -d)"
  host=build/debug/NEKYIA.app/Contents/MacOS/nekyia-canvas
  id=$(node tools/canvas-fig/phase-shift.mjs | "$host" document | plutil -extract id raw -)
  request=$(printf '{"id":"%s","targets":[{"width":1100,"state":"rest"},{"width":1100,"state":"open"},{"width":390,"state":"rest"},{"width":390,"state":"open"}]}' "$id")
  printf '%s' "$request" | "$host" check
  printf '%s' "$request" | "$host" fig > "$NEKYIA_CANVAS_DIR/Phase Shift.fig"
  echo "$NEKYIA_CANVAS_DIR/Phase Shift.fig"
)
```

The [Rust document module](../engine/src/bin/canvas/document.rs) validates data and generates the sandboxed [viewer](../Resources/ArtDocument.js). A separate [merger](../engine/src/bin/canvas/merge.rs) handles sibling revisions. The [exporter](../tools/canvas-fig/export.mjs) builds an OpenPencil scene graph, writes a .fig archive and reopens it to compare layers and component references. The export process has a 60-second timeout and a 64 MiB output limit. Run `node scripts/check-art-document.cjs` with Playwright WebKit for preview checks. See [development](development.md) for build and file checks.

## Try a small review

Ask a connected agent to “Draw two 320 × 180 title cards on the canvas. Use the same text on both. Change only the type scale and alignment. Compare them at the intended size, then show me both.”

1. Use `canvas_draw` for a layered scene. Use `canvas_publish` for a self-contained HTML prototype with its own interaction.
2. Fork an existing scene with `canvas_edit` or use `canvas_variants` for parallel directions. Keep layer IDs stable across revisions.
3. Render with `canvas_view`. Use `canvas_compare` for a blind comparison, or `canvas_timeline` to inspect motion at specific times. Record feedback with `canvas_review`.
4. Once a direction is chosen, inspect it with `canvas_inspect` and retrieve the source with `canvas_handoff`. Handoff returns the material for implementation. The agent still needs to make the corresponding project edits.

Published versions are immutable. A revision gets a new identity, so you can inspect the original after trying a change.

## Example tool arguments

For a minimal editable scene, send this object as the arguments to `canvas_draw` on a connected canvas MCP server.

```json
{
  "title": "Title card",
  "width": 320,
  "height": 180,
  "background": "#000000",
  "layers": [
    {
      "id": "heading",
      "type": "text",
      "text": "First light",
      "x": 24,
      "y": 68,
      "w": 272,
      "h": 48,
      "fontSize": 32,
      "fill": "#ffffff"
    }
  ]
}
```

Keep the returned card ID. To move the heading, pass that ID as `id` to `canvas_edit` with `"changes": [{"id":"heading","x":36}]`. Inspect both cards at 320 × 180 before deciding whether the new alignment works. The server's tool declarations define accepted fields and limits.

## Use the same example from a shell

Save the JSON above as `title-card.json` in a temporary directory. From the checkout root, set `card` to its path. This example creates a private scratch directory and runs the helper in a subshell, so it leaves any active project canvas untouched.

```sh
card=/absolute/path/to/title-card.json
(
  set -e
  export NEKYIA_CANVAS_DIR="$(mktemp -d)"
  host=build/debug/NEKYIA.app/Contents/MacOS/nekyia-canvas
  "$host" draw < "$card"
  "$host" list
  echo "Scratch canvas at $NEKYIA_CANVAS_DIR"
)
```

Expect a card ID followed by a list with one entry. In a terminal configured by NEKYIA, `"$NEKYIA_CANVAS_HOST" tools` prints the current schemas. CLI commands drop the `canvas_` prefix and generally take a JSON object on stdin. Use `list` with no arguments and `read ID` for a single card.

## Implementation

- [nekyia-canvas.rs](../engine/src/bin/nekyia-canvas.rs) handles the MCP request loop and card operations. [studio.rs](../engine/src/bin/canvas/studio.rs) declares scene tools, revisions, comparison and handoff.
- [ArtStore.swift](../Sources/Desktop/ArtStore.swift) reads and writes project cards. [ArtPanel.swift](../Sources/Desktop/ArtPanel.swift) hosts the board. [ArtStudioBridge.swift](../Sources/Desktop/ArtStudioBridge.swift) connects web content to the native view.
- [ArtBoard.html](../Resources/ArtBoard.html), [ArtStudio.js](../Resources/ArtStudio.js) and [ArtScene.js](../Resources/ArtScene.js) implement the board and scene behavior. [ArtLibrary.js](../Resources/ArtLibrary.js) manages desktop board state. [ArtPreview.js](../Resources/ArtPreview.js) requests visible thumbnails from a serial, isolated [WebKit renderer](../Sources/Desktop/ArtPreview.swift). The [agent renderer](../scripts/art-render) runs in a separate executable.

For a new layer property, check the tool schema, scene serialization, rendering and fork behavior together. Treat authored HTML and imported content as untrusted. A design should never gain access to terminal input or the host filesystem through the preview bridge.

With Playwright and WebKit available, run `node scripts/check-art-library.cjs` from the repository root. The check uses synthetic cards in both languages and blocks network requests. It covers the camera, click-to-type, drafts, trash, paired previews and narrow windows. For native keyboard routing, launch the packaged executable with `--check-art` followed by an empty temporary output directory. Keep the fixture window in front until it exits.

[Canvas integration tests](../engine/tests/canvas.rs) · [Card storage tests](../Tests/DesktopTests/ArtStoreTests.swift)
