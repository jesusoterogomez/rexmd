# rexmd

rexmd is a Markdown viewer that runs inside a Rex terminal pane, next to the session
that writes the file. It draws the rendered page with the kitty graphics protocol, scrolls with real trackpad input,
and waits for the pane's real size before it paints, so a document opens without a flash at the wrong size.

rexmd is an independent Markdown viewer for Rex. It was inspired by md-viewer and shares no code with it.

What Phase 1 does:

- Renders headings, paragraphs, emphasis, strikethrough, inline code, links (drawn, not yet clickable), lists, task
  lists, block quotes, GitHub alerts, fenced code with syntax highlighting, tables, horizontal rules, footnotes, front
  matter and static images (PNG, JPEG, SVG, and the first frame of a GIF).
- Shows a bar with the file path and a clickable `raw | preview` toggle, a reading-progress strip and a scrollbar
  that can be dragged.
- Switches between the rendered preview and the raw source with line numbers, keeping the reader's place.
- Reloads when the file changes on disk, keeping the reader's place, and follows the pane's Rex theme.

Requirements: macOS 14 or later, a Swift 6 toolchain (the one in Xcode), and Rex.

## Install

```sh
scripts/install.sh
```

`scripts/install.sh` builds a release from source and copies two things into `~/.local/bin`, replacing any earlier
copies: the `rexmd` command and `rexmd-handler.app`. It changes nothing else: it does not edit your `PATH` (it prints
a hint when `~/.local/bin` is missing from it), register any app or change which app opens Markdown files.

Then, from a Rex pane:

```sh
rexmd setup
```

`rexmd setup` makes cmd+click on a Markdown path in Rex open rexmd in a split beside the pane. It:

- copies the handler app to `~/Library/Application Support/rexmd/rexmd-handler.app` and registers it with macOS;
- records the app that opened Markdown files until now in `~/Library/Application Support/rexmd/config.json`, together
  with the paths of `rex` and `rexmd` (when md-viewer was that app, setup records the app md-viewer itself had
  recorded);
- makes the handler app the default app for Markdown files.

The handler app sends Markdown files opened from Rex to rexmd, and sends every other open, for example from Finder,
to the recorded app. If md-viewer was the Markdown handler, setup says so and suggests running `md-viewer uninstall`;
it does not touch md-viewer or its files.

## Use

- Cmd+click a Markdown path in a Rex pane (after `rexmd setup`).
- `rexmd open FILE` opens the viewer in a new pane split to the right of the focused pane.
- `rexmd view FILE` runs the viewer in the current pane.

Keys:

| Key | Action |
| --- | --- |
| `j`, Down | Scroll down three rows |
| `k`, Up | Scroll up three rows |
| Space, Page Down | Scroll down most of a screen |
| `b`, Page Up | Scroll up most of a screen |
| `g`, Home | Jump to the top |
| `G`, End | Jump to the end |
| `r` | Switch between preview and raw source |
| Ctrl-C | Quit (a pane opened by rexmd closes) |

`q` does nothing, so a stray `q` never closes the viewer. Closing the pane in Rex also quits it.

The trackpad and the mouse wheel scroll the page, the scrollbar thumb can be dragged, and a click on `raw` or
`preview` in the bar switches the view.

### Selecting and copying

Drag over the text to select it; double-click selects a word, triple-click a paragraph, Shift-click extends the
selection. Dragging near or past the top or bottom edge scrolls. In raw view line numbers are never selected.

| Key | Action |
| --- | --- |
| Cmd-C | Copy the selection as plain text (the bar shows `Copied`) |
| Shift + arrows | Extend by a character or a line |
| Shift + Option + arrows | Extend by a word or a paragraph |
| Shift + Cmd + arrows | Extend to the start or end of the line or the document |
| Cmd-A | Select everything |
| Escape | Clear the selection |

Rex keeps Cmd-A for its own Select All, so it reaches rexmd only with this block in `~/.config/rex/init.lua`:

```lua
rex.action{
  name = "rexmd_select_all",
  title = "Select All (rexmd aware)",
  run = function(ctx, args)
    local terminal = "com.superlogical.terminal"
    local process = ctx.block_id and rex.block.call(terminal, "process", { block_id = ctx.block_id })
    if process and process.foreground and process.foreground.name == "rexmd" then
      local _, err = rex.block.call(terminal, "write", { block_id = ctx.block_id, data = "\27[97;9u" })
      if err == nil then return { target = "rexmd" } end
    end
    rex.client.queue("pane.select_all")
    return { target = "rex" }
  end,
}
rex.bind("cmd+a", "rexmd_select_all")
```

To see what Rex sends for a key, start the viewer with `REXMD_INPUT_TRACE=1`; input is logged to
`~/Library/Application Support/rexmd/input-trace.log`.

## Check the installation

```sh
rexmd doctor
```

`rexmd doctor` checks that the handler app is installed, that it is the default app for Markdown files, that the `rex`
path recorded by setup still works, and that the viewer receives trackpad scroll events (it asks you to scroll on the
trackpad for a few seconds). Each line says
`ok`, `FAIL` or `skip`; the command exits non-zero when any line fails.

Errors the viewer meets while running never appear on screen. They are written to
`~/Library/Application Support/rexmd/viewer.log`.

## Uninstall

```sh
rexmd uninstall
rm -rf ~/.local/bin/rexmd ~/.local/bin/rexmd-handler.app
```

`rexmd uninstall` gives the Markdown default back to the app setup recorded (TextEdit when none was recorded or that
app is gone), but only while the rexmd handler app is still the default; when another app has become the default, it
leaves that app in place. It then removes `~/Library/Application Support/rexmd/`, which holds the handler app,
`config.json` and `viewer.log`. It leaves the two files in `~/.local/bin`, which the `rm` line above removes. To go
back to md-viewer, run md-viewer's own setup after uninstalling.

## Develop

```sh
swift build
swift test
scripts/e2e.sh
```

`scripts/e2e.sh` builds a release and drives the real viewer in Rex: it opens one viewer pane at a time beside the
pane it runs in, sends it keys, reads its state from `--debug-state`, and closes it. It runs eleven checks (open, first
paint, first paint from the process start, large file, scroll, toggle, toggle keeps the place, resize, reload, empty
file, quit) and then measures performance on `Tests/Fixtures/large.md` (time to the end, idle CPU, memory, and the
work of each frame while paging), failing when a limit is exceeded. Run it from a Rex pane with the Rex window
visible: a pane that Rex.app is not showing never gets its real size, so the viewer never paints.

## What comes next

Phase 1 limits: a code block or table wider than the pane is clipped at its right edge, a link is drawn but does
nothing when clicked, and an animated GIF shows its first frame only.

Phase 2, reading tools:

- Find: Cmd-F and `/` open a search field in the bar, with matches highlighted and stepped through.
- Text selection and copy: drag, double-click or triple-click to select; copy as plain text or as Markdown source.
- Links: a click opens a link; relative Markdown links open in the viewer, with back and forward history.
- Zoom: `+`, `-` and `0` scale the text.
- Code blocks and tables wider than the pane scroll sideways.
- A setting to reuse one viewer pane per tab, and the Rex binding that sends Cmd-F to the viewer.

Phase 3: animated GIFs and Mermaid diagrams.

## Third-party software

The third-party components that rexmd includes, with their licences, are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
