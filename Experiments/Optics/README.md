# NEKYIA Optics

Compare a glass selection with a solid fill in the sidebar and three floating panels. This experiment has a separate bundle ID and uses three temporary zsh sessions. The normal alpha build excludes the experiment's frame observation code.

```sh
swift package resolve
bash scripts/optics.sh
open "build/prism52/NEKYIA Optics.app"
```

Select a row or focus a terminal. `⌘G` switches the material in the sidebar and floating panels. `⌘K` opens search.

With a panel open, `⌘1` selects search, `⌘2` desks and `⌘3` the tool picker. Drag the six dots at the lower left to move the panel. Escape returns focus. Reduced transparency or increased contrast in macOS selects the solid fill.
