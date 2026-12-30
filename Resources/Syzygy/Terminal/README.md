# Syzygy in a terminal

The NEKYIA mark as it appeared in the first Prism terminal. Use a black background, a terminal with 24-bit color and at least 39 columns. From the repository root, run the following command.

```sh
cat Resources/Syzygy/Terminal/Syzygy.ans
```

[Syzygy.ans](Syzygy.ans) contains the original ANSI colors. [Syzygy.txt](Syzygy.txt) contains the same UTF-8 characters without color. The 38 × 19 grid includes the original padding and assumes cells twice as tall as they are wide. For raw terminal output without line-ending translation, convert LF to CRLF.

The [reference capture](Prism-reference.png) shows the original `Pane.mark(19)` rendering of [Silver.png](../Silver.png). The ANSI file is sufficient to reproduce the output.
