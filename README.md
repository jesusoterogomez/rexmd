# rexmd

A fast and beautiful Markdown viewer for Rex ✨

![rexmd reading a linked guide in two Rex panes](https://github.com/user-attachments/assets/4f4f6245-a6dd-493a-9adc-ee6f9a9575b1)

> **A note from the author 🫶**
> 
> Yes, this project is heavily built with AI. But I obsess (to a fault) over the tiniest of details of how things work, behave and how they feel like to use.
> So you can be sure I'm being a demanding judge of how the project evolves.
>
> My goal is for `rexmd` to feel as native and first-party as possible, even where Rex has its limits. Feedback is welcome 🙏

- **Opens beside your work:** Cmd+click a Markdown path in Rex, or run `rexmd open FILE`, and it opens in a split next
  to the pane.
- **Live:** the page reloads as the file changes, an agent's plan included, and keeps your place.
- **Preview and raw:** the rendered page, or the source with line numbers; `r` switches and keeps your place.
- **Smooth scrolling:** trackpad momentum and rubber band; wide code blocks scroll sideways on their own.
- **Find, select, copy:** Cmd-F highlights every match, in preview and raw; drag, double- or triple-click, then Cmd-C.
  Hover a code block for its copy button.
- **Mermaid diagrams:** a `mermaid` block is drawn as its diagram, in the colours of your theme. A wide one scrolls
  sideways like wide code, and a click opens it full-pane to pan and zoom.
- **Links:** heading links jump; Cmd-click opens URLs and files, and Markdown files in a new pane.
- **At home in Rex:** follows the pane's theme, light or dark; Cmd-= and Cmd-- zoom the page.

## Install

Requires macOS 14 or later and Rex.

```sh
brew install jesusoterogomez/tap/rexmd
rexmd setup
```

`rexmd setup`, run in a Rex pane, turns on Cmd+click and adds the Rex keys. Then Cmd+click a Markdown path in Rex, or
run `rexmd open FILE`.

To build from source instead, with a Swift 6 toolchain (the one in Xcode), run `scripts/install.sh` in a clone of this
repository, then `rexmd setup`. It installs into `~/.local/bin`.

## Keys

| Key | Action |
| --- | --- |
| `j` / `k`, arrows | Scroll down or up |
| Space / Shift-Space or `b` | Page down or up |
| `g` / `G` | Top or end |
| `r` | Preview or raw |
| Cmd-F | Open find |
| Enter / Shift-Enter | In find: next or previous match (or the ▼ / ▲ buttons) |
| Cmd-C | Copy the selection |
| Cmd-A | Select the whole document |
| Escape | Close find (or its ✕ button); else clear the selection |
| Cmd-= / Cmd-- / Cmd-0 | Zoom in, out, reset |
| Ctrl-C | Quit |

## Docs

- [Usage](docs/usage.md): every key and mouse action, setup, `rexmd doctor`, troubleshooting
- [How it works](docs/how-it-works.md): layout, tiles, kitty graphics, scrolling
- [Development](docs/development.md): build, tests, end-to-end checks, repository layout

## Inspiration

- [md-viewer](https://github.com/good-banana/rexworks/tree/main/md-viewer) by good-banana, a Markdown preview for Rex
  panes.
- [Warp](https://www.warp.dev)'s Markdown viewer, which shows a rendered document right inside the terminal.

## Licence

MIT, see [LICENSE](LICENSE). Third-party software and licences: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
