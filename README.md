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
| `[` / `]`, Cmd-[ / Cmd-] | Go back or forward through the links followed |
| Cmd-F, `/` | Find: type to search, Enter or Shift-Enter for the next or previous match, Tab to keep the matches and close the field |
| `n` / `N` | Next or previous match, while matches are kept |
| Shift + arrows | Extend the selection; with Option by word or paragraph, with Cmd to the line or document end |
| Cmd-C | Copy the selected text |
| Cmd-A | Select the whole document |
| Cmd-= or Cmd-+ / Cmd-- / Cmd-0 | Zoom the page in, out, or back to 100 % |
| Escape | Close find and clear its matches; else clear the selection |
| Ctrl-C | Quit the viewer |

- **Key block:** Cmd-A, Cmd-F, the zoom keys and Cmd-[ / Cmd-] need the Rex key block that `rexmd setup` adds; setup
  and uninstall reload Rex so the change takes effect at once. After updating rexmd, run `rexmd setup` again to get
  Cmd-F; `/` works without it.
- **Find:** the bar's centre shows the query and `3 of 17`; every match is highlighted, in preview and in raw. The
  search ignores case until the query has a capital letter. [Usage](docs/usage.md#find) has the rest.
- **Mouse:** drag, double-click or triple-click to select; Shift-click extends. A click or Cmd-click on the path in
  the bar reveals the file in Finder.
- **Links:** a click follows a link: a heading on the page, another Markdown file in the pane (`[` goes back), or a URL
  or other file through `rex open`. The pointer over a link underlines it and shows where it leads in the bar.
- **Wide code blocks:** swipe sideways, or Shift with the wheel, over a block to scroll it on its own.

## Uninstall

`rexmd uninstall && rm -rf ~/.local/bin/rexmd ~/.local/bin/rexmd-handler.app`

## Docs

- [Usage](docs/usage.md): every key and mouse action, setup, `rexmd doctor`, troubleshooting
- [How it works](docs/how-it-works.md): layout, tiles, kitty graphics, scrolling
- [Development](docs/development.md): build, tests, end-to-end checks, repository layout

Third-party software and licences: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
