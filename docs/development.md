# Developing rexmd

## Build and test

```sh
swift build
swift test
```

The package needs macOS 14 or later and a Swift 6 toolchain. Its only package dependency is swift-cmark, pinned by
revision in `Package.swift`. Tests use Swift Testing.

- **Reference images.** `RexmdRenderTests` compares drawn tiles of `Tests/Fixtures/sample.md` with the PNGs in
  `Tests/Fixtures/references/`. A mismatch writes `<name>.actual.png` beside the reference (git-ignored). After an
  intended change in drawing, run `REXMD_RECORD=1 swift test` once to record new references, then run `swift test`
  again without the variable; a run with it set always fails, so it cannot be left on by mistake.
- **Large fixture.** `Tests/Fixtures/large.md` (50,000 lines) is git-ignored. `PageTests` writes it when it is missing,
  and `scripts/make-large-fixture.sh` writes it by hand.

To run a local build in the current Rex pane without installing it:

```sh
swift build -c release
.build/release/rexmd view Tests/Fixtures/sample.md
```

`--debug-state PATH` makes the viewer write its state (sizes, offset, mode, timings, what the first paint waits for) as
JSON to `PATH`; the end-to-end checks read it.

## Diagnostics

An environment variable for finding out what the viewer receives; it is not needed for normal use.

- **`REXMD_INPUT_TRACE=1`:** logs every read of input except pointer motion (keys, clicks, wheel ticks, sideways
  ticks, terminal replies) with the events parsed from it, every new pane size, and each press on the file path with
  whether Cmd was held, to `~/Library/Application Support/rexmd/input-trace.log`.

## End-to-end checks

```sh
scripts/e2e.sh
```

`scripts/e2e.sh` builds a release and drives the real viewer in Rex. It opens one viewer pane at a time to the right
of the pane it runs in, sends it keys with `rex send`, reads its state from `--debug-state`, and closes it. It runs
eleven checks (open, first paint, first paint from the process start, large file, scroll, toggle, toggle keeps the
place, resize, reload, empty file, quit) and then measures performance, at rest on `Tests/Fixtures/sample.md` and on
`Tests/Fixtures/large.md`, against the limits
listed in [How it works](how-it-works.md#performance-limits). It stops at the first failure and prints the expected
and actual values. It needs `jq`.

Run it from a Rex pane with the Rex window visible on screen: a pane that Rex.app is not showing never gets its real
size, so the viewer never paints and every check fails.

## Scripts

| Script | What it does |
| --- | --- |
| `scripts/install.sh` | Builds a release and copies `rexmd` and `rexmd-handler.app` into `~/.local/bin` |
| `scripts/build-app.sh` | Builds `rexmd-handler.app` beside the release binary, signed ad hoc, without installing it |
| `scripts/e2e.sh` | Runs the end-to-end checks and performance limits on the real viewer in Rex |
| `scripts/make-large-fixture.sh` | Writes the 50,000-line `Tests/Fixtures/large.md` |
| `scripts/embed-highlightjs.sh` | Regenerates `EmbeddedHighlightJS.swift` after `highlight.min.js` is replaced |

## Releasing

- **Key block revision.** When a release changes the Rex key block (`RexKeyBlock.body`), raise
  `RexKeyBlock.revision` by one and update the stamp pinned in `KeyBlockUpdateTests`, which fails until you do.
  Upgraded viewers refresh earlier blocks themselves only when the key bindings are unchanged. A release that adds,
  removes or rebinds a key needs every user to run `rexmd setup`, so say so in the release notes.
- **Homebrew caveats.** The formula in the coming tap should print this after install and upgrade:

  ```ruby
  def caveats
    <<~EOS
      Run `rexmd setup` once from a Rex pane. It makes Cmd-click on a Markdown path open rexmd, and adds
      rexmd's key block (Cmd-A, Cmd-F, zoom keys, silent sidebar swipe) to Rex's init.lua.

      Upgrades refresh that block automatically the first time a viewer opens, unless a release
      changes its keys. Then the viewer's bar asks you to run `rexmd setup` again.
      `rexmd doctor` checks the installation.
    EOS
  end
  ```

## Repository layout

| Path | Contents |
| --- | --- |
| `Sources/rexmd` | The `rexmd` command: `view`, `open`, `setup`, `uninstall`, `doctor` |
| `Sources/RexmdHandler` | `rexmd-handler.app`, the default Markdown app that routes opens from Rex to rexmd |
| `Sources/RexmdViewer` | The viewer loop: frames, tiles, input, selection, zoom, theme and file watching |
| `Sources/RexmdDocument` | Markdown parsing with cmark-gfm into blocks, front matter and heading anchors |
| `Sources/RexmdLayout` | TextKit layout of the preview and raw pages, syntax highlighting, images, tables and Mermaid diagrams (the vendored `mermaid.min.js` is in `Resources/`, shipped inside the handler app, not compiled in) |
| `Sources/RexmdRender` | Drawing pages into tiles and drawing the bar and scrollbar |
| `Sources/RexmdScroll` | The scroll model, rubber band, scrollbar and bar geometry |
| `Sources/RexmdTerminal` | Terminal input parsing, kitty graphics commands, pane size and terminal modes |
| `Sources/RexmdSetup` | Setup, uninstall, doctor, the Rex key block and the handler's routing |
| `Sources/CShm` | POSIX shared memory calls and the crash handler that unlinks leftover objects |
| `Support/Info.plist` | The handler app's bundle information |
| `Tests/` | One test target per module, and `Tests/Fixtures` with the sample document and reference images |
| `docs/sample/` | A small linked document set for trying the viewer |
| `docs/demo/` | The linked guide shown in the README's demo |
