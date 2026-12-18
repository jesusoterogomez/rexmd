# rexmd

A Markdown viewer for Rex terminal panes. It draws each page as pixels, so headings, code, tables and images look
like a rendered document, and the page scrolls smoothly with the trackpad.

![rexmd beside a Rex session](docs/screenshot.png)

- **Preview and raw:** the rendered page, or the source with line numbers; `r` switches and keeps your place.
- **Trackpad scrolling:** system momentum and rubber band; wide code blocks scroll sideways on their own.
- **Select and copy:** drag, double-click, triple-click or Shift + arrows, then Cmd-C.
- **Find:** Cmd-F highlights every match, in preview and in raw.
- **Links and history:** headings, Markdown files and URLs open on a click; `[` and `]` go back and forward.
- **Zoom, live reload, themes:** Cmd-= and Cmd-- zoom, the page reloads when the file changes and follows Rex's colours.
- **Cmd+click:** a Markdown path in Rex opens in a split beside the pane.

## Install

Requires macOS 14 or later, Rex, and a Swift 6 toolchain (the one in Xcode).

```sh
scripts/install.sh
rexmd setup
```

`scripts/install.sh` builds rexmd into `~/.local/bin`. `rexmd setup`, run in a Rex pane, turns on Cmd+click and adds the
Rex keys. Try it with `rexmd view docs/sample/README.md`.

## Keys

| Key | Action |
| --- | --- |
| `j` / `k`, arrows | Scroll down or up |
| Space / `b` | Page down or up |
| `g` / `G` | Top or end |
| `r` | Preview or raw |
| `[` / `]` | Back or forward through links |
| Cmd-F, `/` | Find |
| Cmd-C | Copy the selection |
| Cmd-A | Select the whole document |
| Escape | Close find; else clear the selection |
| Cmd-= / Cmd-- / Cmd-0 | Zoom in, out, reset |
| Ctrl-C | Quit |

## Docs

- [Usage](docs/usage.md): every key and mouse action, setup, `rexmd doctor`, troubleshooting
- [How it works](docs/how-it-works.md): layout, tiles, kitty graphics, scrolling
- [Development](docs/development.md): build, tests, end-to-end checks, repository layout

Third-party software and licences: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
