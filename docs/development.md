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
- **Compatibility corpus.** `CompatibilityTests` parses, lays out and draws every file in `Tests/Fixtures/compat/`
  (CommonMark and GFM edge cases, raw HTML, scripts and emoji, math, code fences, front matter, images, Mermaid) and
  documents it makes itself (10 MB on one line, 10,000-item lists, a thousand levels of nesting, CR line endings,
  invalid UTF-8, NUL bytes), each within a time and memory budget. It fails on text the page loses (an HTML block's
  text and every image tag's alt text included), Markdown markers left in the text, and lines that overlap or leave
  the column. `REXMD_COMPAT_OUT=<folder>` keeps the drawn tiles there as PNGs; `REXMD_COMPAT_DIR=<folder>` adds that
  folder's Markdown files as cases, such as READMEs fetched for a check (keep them out of the repository);
  `REXMD_COMPAT_TIMES=1` prints each case's time and memory, and how many HTML tags it shows as source. A crash or a hang stops
  the run, so run it under a timeout when hunting one: `swift test --filter CompatibilityTests`.

To run a local build in the current Rex pane without installing it:

```sh
swift build -c release
.build/release/rexmd view Tests/Fixtures/sample.md
```

A local build draws Mermaid diagrams with the library in the handler app beside it, which `scripts/build-app.sh`
builds, else with the one `rexmd setup` installed in Application Support. It never reads the checkout's copy.

## Diagnostics

Flags and environment variables for development and for finding out what the viewer receives. None is needed for
normal use.

- **`rexmd view FILE --debug-state PATH`:** writes the viewer's state (sizes, offset, mode, timings, the loop's rate,
  what the first paint waits for) as JSON to `PATH` while it runs. The end-to-end checks read it.
- **`REXMD_INPUT_TRACE=1`:** appends every read of input to `~/Library/Application Support/rexmd/input-trace.log`,
  escaped, with the events parsed from it: keys (the text typed into find included), clicks and where they land, wheel
  and sideways ticks, the terminal's replies, and the bytes of anything pasted into the pane. Reads of pointer motion
  alone are left out. It also logs every new pane size and each press on the file path or on a link that opens with
  Cmd, with whether Cmd was held. The file stays until you delete it; past 1 MB it moves to `input-trace.log.1`. Use it
  only while you look into a problem, and delete the log afterwards.
- **`REXMD_SWIPE_GUARD=0`:** the viewer leaves Rex's sidebar swipe alone (see
  [Usage](usage.md#rexs-sidebar-swipe-pauses-over-rexmd)).
- **`rexmd swipe-watchdog`:** not for running by hand. The viewer starts it, detached, to turn Rex's sidebar swipe back
  on when the viewer that paused it is gone.

For tests only:

- **`REXMD_RECORD=1 swift test`:** records new reference images (see above).
- **`REXMD_DIAGRAM_PNG=PATH swift test`:** keeps the diagram the vendored Mermaid draws in `DiagramTests` as a PNG at
  `PATH`, for a look.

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
| `scripts/install.sh` | Builds a release and copies `rexmd` and `rexmd-handler.app` into `~/.local/bin`, stripped of local symbols and signed ad hoc |
| `scripts/build-app.sh` | Builds `rexmd-handler.app` beside the release binary, stripped of local symbols and signed ad hoc, without installing it; its options go to `swift build` |
| `scripts/release.sh` | Builds a universal release tarball and the Homebrew formula for it (see [Releasing](#releasing)) |
| `scripts/e2e.sh` | Runs the end-to-end checks and performance limits on the real viewer in Rex |
| `scripts/make-large-fixture.sh` | Writes the 50,000-line `Tests/Fixtures/large.md` |
| `scripts/embed-highlightjs.sh` | Regenerates `EmbeddedHighlightJS.swift` after `highlight.min.js` is replaced |

The installed binaries keep their global symbols only: a crash report from them names the public functions that one
module calls in another, about a third of all functions. A frame in an internal or private function, or in a closure,
shows as an offset from the nearest named function before it. For full names, reproduce the crash with
`.build/release/rexmd`, which `swift build -c release` leaves unstripped.

## Releasing

rexmd ships as a prebuilt universal binary (arm64 and x86_64, macOS 14 or later) through the tap
`jesusoterogomez/homebrew-tap`, so users run `brew install jesusoterogomez/tap/rexmd`. The keg holds
`libexec/rexmd` with `libexec/rexmd-handler.app` beside it, and `bin/rexmd` links to `libexec/rexmd`; rexmd resolves
that link to find the app and the Mermaid library.

1. Set the version in `Sources/RexmdSetup/RexmdVersion.swift` and `CFBundleShortVersionString` in
   `Support/Info.plist` (a test checks they match), commit, and push `main`.
2. Run `scripts/release.sh VERSION` (for example `0.2.0`) on `main`. It checks that the tree is clean and at
   `origin/main`, builds both architectures, strips, signs ad hoc and verifies, checks that no build machine path is
   left, and writes `.build/dist/rexmd-VERSION-macos.tar.gz` and `.build/dist/rexmd.rb`, the formula with the
   tarball's sha256. It tags, pushes and uploads nothing.
3. Run the commands it prints: `git tag -s vVERSION`, `git push origin vVERSION`, and `gh release create` with the
   tarball.
4. Copy `.build/dist/rexmd.rb` to `Formula/rexmd.rb` in the tap, commit and push.
5. Check it: `brew update && brew upgrade rexmd` (or `brew install jesusoterogomez/tap/rexmd`), `brew test rexmd`,
   `rexmd --version` and `rexmd doctor`.

To try a formula before publishing, `scripts/release.sh --local VERSION` skips the git checks and points the formula
at the local tarball. Install it from a scratch tap: `brew tap-new --no-git you/local`, copy the formula into its
`Formula` directory, `brew install you/local/rexmd`, then `brew uninstall rexmd` and `brew untap you/local`.

The tarball is not notarized. Homebrew quarantines cask downloads but not formula downloads, so Gatekeeper does not
check it; the ad hoc signatures satisfy Apple silicon's rule that code be signed.

- **Key block revision.** When a release changes the Rex key block (`RexKeyBlock.body`), raise
  `RexKeyBlock.revision` by one and update the stamp pinned in `KeyBlockUpdateTests`, which fails until you do.
  Upgraded viewers refresh earlier blocks themselves only when the key bindings are unchanged. A release that adds,
  removes or rebinds a key needs every user to run `rexmd setup`, so say so in the release notes.
- **Homebrew formula.** `scripts/release.sh` holds the formula, its caveats (run `rexmd setup` once; upgrades refresh
  the key block unless its keys change) and its test, which runs `rexmd --version` and checks that `rexmd doctor` finds
  the handler app and the Mermaid library in the keg. Change the formula there, not only in the tap.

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
