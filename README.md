# rexmd

A Markdown viewer that runs inside a Rex terminal pane, drawn in pixels, with trackpad scrolling.

<!-- Screenshot still to be captured; then uncomment: ![rexmd beside a Rex session](docs/images/screenshot.png) -->

## Install

Requires macOS 14 or later, Rex, and a Swift 6 toolchain (the one in Xcode) to build.

```sh
scripts/install.sh   # builds and copies rexmd into ~/.local/bin
rexmd setup          # run in a Rex pane: cmd+click on a Markdown path opens rexmd in a split
```

Try it: `rexmd view docs/sample/README.md`. [Usage](docs/usage.md#install-and-setup) lists what setup changes.

## Keys

| Key | Action |
| --- | --- |
| `j` / `k`, arrows | Scroll down or up three rows |
| Space / `b` | Scroll down or up most of a screen |
| `g` / `G` | Jump to the top or the end |
| `r` | Switch between the rendered preview and the raw source |
| Cmd-C | Copy the selected text |
| Cmd-A | Select the whole document |
| Cmd-= / Cmd-- / Cmd-0 | Zoom the page in, out, or back to 100 % |
| Ctrl-C | Quit the viewer |

## Uninstall

`rexmd uninstall && rm -rf ~/.local/bin/rexmd ~/.local/bin/rexmd-handler.app`

## Docs

- [Usage](docs/usage.md): every key and mouse action, setup, `rexmd doctor`, troubleshooting
- [How it works](docs/how-it-works.md): layout, tiles, kitty graphics, scrolling
- [Development](docs/development.md): build, tests, end-to-end checks, repository layout

Third-party software and licences: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
