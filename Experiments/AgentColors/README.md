# Agent terminal colors

**View → NEKYIA Agent Colors** toggles the experimental palette on this Mac. It starts off. The setting applies to terminals launched as agents, including workers. Plain zsh sessions retain their colors even if you start an agent manually inside one.

The renderer copies the frame palette for indexed colors and adjusts RGB attributes while preparing text. SwiftTerm's stored cells, terminal output and key events stay intact. A CLI still decides which lines to print or collapse.

## Standalone comparison

From the repository root, run `bash scripts/agent-colors.sh --check`. Open `build/prism55/NEKYIA Colors.app` for a manual comparison. It uses LabTerm and Metal with fixed samples from [Transcripts.swift](Transcripts.swift). No commands in those samples execute.

- Space switches palettes. **Original** shows the source colors.
- `⌘1`, `⌘2` and `⌘3` enlarge one example. `⌘0` or Escape returns to the grid.
- Drag to select text and press `⌘C` to copy.

The check compares restored frames and terminal state, including history. The `--check-prism` scenario covers focus, process identity and the zsh exception.

The mapping uses hue and has no knowledge of the meaning a program assigns to a color. Switch to Original for color swatches and terminal graphics.
