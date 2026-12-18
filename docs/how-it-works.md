# How rexmd works

A Rex pane is always a terminal: there is no web view and no API for a pane's position on screen. rexmd therefore
draws the page itself, as pixels, and shows them with the kitty graphics protocol.

## From Markdown to pixels

1. **Parse.** `RexmdDocument` runs cmark-gfm (swift-cmark) on the file and turns its tree into blocks, with front matter
   split off and every block's source lines kept, so a place in the page maps back to a source line.
2. **Lay out.** `RexmdLayout` builds an attributed string from the blocks and lays it out with TextKit 1
   (`NSLayoutManager`), in device pixels. The first 2,000 source lines are built when the page is made; the rest is
   built and laid out in steps of about 1.5 ms between frames, so a large file paints at once and finishes in the
   background. Positions below the laid-out part are estimates until layout reaches them. Code blocks are highlighted
   by a vendored highlight.js running in JavaScriptCore on a background queue. The raw view is a second page built
   from the source lines, with a line-number gutter.
3. **Rasterize.** `RexmdRender` draws the page as tiles: bands 512 px tall and as wide as the page's drawn columns.
   The preview's reading column is at most 760 pt wide, so in a pane much wider than that a tile covers only the
   column and a margin either side (`Page.drawnColumns`), and one background image fills the margins beside it. On a
   pane 4,560 px wide a tile is 3.3 MB instead of 9.3 MB. The raw view's tiles reach from the gutter through its
   widest line (`RawColumns`, without wrapping any differently): lines of characters the monospaced font has are
   counted in advances, and the few with others (symbols, CJK, emoji) are measured with Core Text; a document whose
   longest line wraps, or with more than 200 lines to measure, uses the whole width, as narrower panes do. In that
   pane a raw tile of `README.md` is 4.5 MB, of `docs/usage.md` 4.9 MB and of `Tests/Fixtures/large.md` 3.5 MB,
   instead of 9.3 MB.

## Mermaid diagrams

Mermaid is not compiled into rexmd. The library, `mermaid.min.js`, is installed inside `rexmd-handler.app`, and nothing
of it is touched until a document with a `mermaid` block is read and one of its diagrams has never been drawn: only then
is the file read, WebKit loaded (it is not linked; the viewer opens it with `dlopen`) and one offscreen `WKWebView` made,
which evaluates the library once. Whether to start is decided as soon as the file is parsed, and the web view is made
right after the first paint, not when the block scrolls into view; it is not made earlier because making it takes tens
of milliseconds of the main thread, which would hold that paint back. A document without a diagram, or whose diagrams
are all in the disk cache, never starts any of this. The web view draws one diagram at a time: Mermaid renders the SVG,
WebKit draws it on a canvas at the page's pixel scale (on a canvas kept in memory when it cannot give one a GPU
buffer), and the PNG comes back to be decoded on a background queue, so the frame loop never waits on it. Until then the block
is an empty box in the code background, as tall as the diagram was the last time it was drawn (at another zoom or in
another theme), or else as an estimate from its kind and shape (the longest path and widest rank of a graph, the
messages of a sequence diagram); its source shows only if Mermaid cannot draw it. When the image arrives, new pages are
laid out and swapped in at the reader's place, as for a file change. Results are kept in memory by source text, theme
colours and scale, so a reload or a new width draws nothing again, while a zoom or theme change does. The web view is
let go 20 seconds after the last diagram was asked for, never while one is being drawn, or as soon as the file no
longer has one; the next diagram to draw makes it again. Its data store is kept in memory only, so WebKit's web
content and networking processes end with it (about 50 MB together with the memory rexmd gives back), and its GPU
process on WebKit's own timer a minute or so later.

Drawn diagrams are also kept on disk, in `~/Library/Caches/rexmd/diagrams`: one file per diagram with its PNG and its
natural size (or Mermaid's error), named by a hash of the source, the theme colours and the Mermaid configuration made
of them, the scale, the drawing script and the library file itself (its size and modification time). Files are read and
written on a queue of their own, never the frame loop; once they pass 32 MB, the least recently read go until they take
24 MB. A diagram not in memory is looked for there first, so a document opened again shows its diagrams with no web
view at all: the first paint waits up to 150 ms for a diagram in the first screen that is being read, so it is painted
with its picture instead of an empty box. The diagram viewer's zoomed drawings are not kept on disk.

A diagram is drawn at its natural size; one wider than the column gets a box in the same sideways-scrolling machinery
as a wide code block. Drawing a block's tiles again for each sideways step would hand the terminal one tile per step
for a block inside one tile, two for one across a tile edge and several for a tall one, and Rex spends several
milliseconds on each tile it takes in. So once a wide block starts moving, a picture of it at every offset side by side
is made once and placed over the part of the page where it moves, above the tiles, with its sideways indicator as a
small image over it. Each step, from the trackpad, the wheel or a mouse drag on a diagram, only places the picture again
from another x, a few hundred bytes. A diagram's picture is its bitmap on the page's background, made off the main
thread straight into shared memory and placed over its box. A code block's is drawn by the page itself, the same way
its tiles are, so it matches them pixel for pixel (colours, the selection, find matches, the box inside a quote or an
alert): the column inside the box's padding, cut to the rows within 128 px of the view and, for lines too long for one
picture (8,192 px, 16 million pixels), to the columns around what shows; a step past those columns makes a new one,
and a view moved to rows it lacks ends it. Anything else that changes the page under a sliding block, such as a
selection, a find match or colours arriving, ends the slide too, and the tiles are drawn again. Once it rests and the
indicator has faded, the tiles under it are drawn again at the new offset and the picture is deleted in the same update. The full-pane diagram viewer holds one image of the diagram at the current zoom, made off the
main thread straight into shared memory on the page's background, and panning only moves its placement. A zoom step
first shows the drawing in hand scaled to the new size, then, once the zoom rests, Mermaid draws the diagram at that
scale; those drawings are kept apart from the page's, the latest four only. No image passes 10,000 px a side or 16
million pixels, which bounds the zoom of a large diagram.

## Tiles in shared memory

Each tile is drawn into a POSIX shared memory object (`/rexmd-<pid>-<n>`) and handed to the terminal with a kitty
graphics transmit command (`t=s`); the terminal reads the pixels and unlinks the object. The objects are made, mapped
and filled with the page's background a few at a time on a background queue, ahead of need, so a frame only draws the
tile's content. A crash handler unlinks any object the terminal has not read yet. Uploaded tiles stay in the terminal
under their image ids, in a cache of about 64 MB that evicts the least recently used tile. The cache always has room
for the tiles in view, one ready beyond them each way and two to spare, even when that takes more than 64 MB. Before
this, on a 5K display's full-screen pane, 64 MB held fewer tiles than the view and its two neighbours. Each
neighbour made in an idle frame evicted the other, so the viewer sent Rex about 90 tiles of 9.3 MB a second until
the next input. A tile that changes (a
selection, a finished highlight, a decoded image) is redrawn from its kept pixels (the visible tiles' own shared
memory, still mapped), drawing only the rows that changed.

## Frames and placements

The display's refresh runs the frames while anything moves, and a timer the rest (the run loop, below). A frame reads
the pane size, runs any layout step that is due, steps the scroll model,
makes any missing visible tile, and writes one synchronized update (mode 2026), or nothing when nothing changed. The
view is a set of kitty placements: each one shows a slice of a tile at a row of the pane, shifted by a pixel offset
inside the cell, so scrolling moves placements and uploads nothing new. Idle frames prepare the next tile above and
below the view. A frame that scrolls the view starts no further tile once it has spent 2 ms drawing; when the view
moves faster than that allows (more than about three tiles' height a frame), the tiles left show blank for a frame or
two and the next frames make them. Updates are written to the terminal from a writer queue, so the main thread never
waits while the terminal is busy taking in tiles; until it has taken the last update, no new frame is drawn.

The bar (file path, `raw | preview` toggle, progress strip) and the scrollbar are drawn the same way, as separate
images placed over the page.

Nothing is painted until the pane has its real size: a new Rex pane reports 80x24 cells at first, and the viewer waits
until a different size has held steady, so a document never flashes at the wrong size.

### The run loop

A viewer left open costs next to nothing: the timer's rate follows what the viewer is doing, decided at the end of
each frame by one function (`loopRate`, FrameLoop.swift) from what the frame found.

| Rate | When |
| --- | --- |
| Every refresh of the display (every 8 ms until it is known) | Something moves (a spring, momentum, the rubber band, `G` heading for the end, a fade, a code block or diagram sliding sideways, a diagram coasting after a drag, a drag, a note in the bar); input came in during the last 0.5 s; work is left (layout, pages being replaced, a search, a diagram being drawn or read from disk, tiles to make or prepare, an update the terminal has not taken yet); or before the first paint |
| Every 0.25 s | The pointer rests over the pane: its leaving, which the terminal does not report, and the swipe guard's lease are checked |
| Once a second | Otherwise: the theme's colour query, and every 5 s the display scale |

At full rate a display link of the display showing Rex's window (the one the scale check finds) runs one frame right
after each refresh, drawn for the time of that refresh: 120 a second on a ProMotion display, 60 on a 60 Hz one. Every
refresh then shows the page as far along as the time since the last, where an 8 ms timer beat against the refresh,
now and then showing a frame twice or skipping one, and on a 60 Hz display drew frames that were never shown. A
display check that finds Rex on another display moves the link there; while the link is quiet (its display asleep),
the timer runs frames every 50 ms. Layout gets time per frame in proportion to the time between frames, so a page is
laid out as fast at 60 Hz as at 120 Hz. Measured in a pty against the display's own refreshes while `j` was held on
`Tests/Fixtures/large.md`, the refreshes whose step was uneven by more than 2 ms fell from 13 % to 4 % at 120 Hz, and
at 60 Hz (asked of the display link on a 120 Hz display) from 17 % to 4 %, with half the frames.

The slow rates let macOS coalesce their wakeups. Anything that changes the viewer's state between frames wakes the
loop for a frame at once, which then sets the rate again: input from the terminal, a trackpad gesture that moves the
page, a new pane size (SIGWINCH), a changed file, a finished highlight, image or diagram, a picture made off the main
thread, a colour answer that completes a new theme, the app in front changing. While the pointer is over the pane, a
global `NSEvent` monitor for pointer motion (which, like the scroll monitor, needs no permission) wakes the loop on
any move, so the pointer leaving the pane is seen at once; between moves nothing needs looking at. Rex sends nothing
for Cmd pressed alone, so a monitor for modifier changes wakes the loop while a hint that lights up with Cmd shows; until
that monitor has reported a change, the hint's frames read Cmd every frame instead. A pane that a new size moves to
another display is checked for its scale at once. Before the first paint frames run at full rate, so it comes as soon
as the size holds, except in a pane that has had no size of its own for 2 s (its window not on screen), which waits
for SIGWINCH and looks a few times a second.

Measured on `docs/demo/gear.md` and `docs/demo/brew-flow.md` left alone for 30 s: about 0.1 % CPU and one or two
idle wakeups a second, where an 8 ms timer that never stopped took about 1 % to 1.7 % and 60 to 200 wakeups a second.
While a Mermaid web view is kept (up to 20 seconds after the last diagram was drawn), WebKit's own threads add about
0.6 %.

## Scrolling

The terminal reports the wheel as ticks, one per text row, with no distance and no gesture phase. rexmd also installs a
global `NSEvent` scroll monitor, which needs no permission and receives every precise trackpad event on the system,
with its distance, gesture phase and momentum phase. The two are matched: a wheel tick from the terminal within 0.15 s
of trackpad events claims that gesture for this pane, and from then on the trackpad distances move the page one to
one, with the system's momentum and a rubber band at the edges. A tick with no trackpad event behind it, from a plain
mouse wheel, moves the page one row through a spring. When the monitor cannot be installed, the viewer scrolls from the
ticks alone.

A global monitor hears every scroll in every app, and each event wakes the process, so the monitor is installed only
while this pane can be scrolled (`ScrollMonitorScope`): while Rex is in front, while the terminal's reports have the
pointer over the pane, and until a gesture it heard ends with its momentum (fingers that lift with no momentum keep it
0.3 s), so Rex going to the back mid-gesture loses nothing. Otherwise it is removed, and scrolling in other apps does
not wake the viewer at all. The app in front changing and the pointer's reports wake the loop, which installs or
removes the monitor at the end of that frame; with Rex in front it is in place before the gesture, so its first event
is heard. While it is installed, an event sent to another app's window (an inactive window under the pointer scrolls
too) is dropped at once, the window's owner looked up once per window. Measured on an idle viewer while another app in
front took 456 scroll events in 18 s: with the monitor always installed, 27 event deliveries and 110 thread wakeups a
second and 0.35 % CPU; scoped, 1.5 and 16 and 0.07 %, as when nothing scrolls.

macOS also scrolls an inactive window under the pointer, so a Rex pane can be scrolled with another app in front. Then
the monitor goes in at the terminal's first report of the pointer over the pane, at the latest the gesture's first
wheel tick, and the gesture is heard from its next event: the ticks before it move the page a row each through the
spring, as a mouse wheel's would, and the next tick claims the rest of the gesture as usual.

The diagram viewer and wide code blocks do not wait for a tick: a gesture made while the system pointer is over the pane,
placed there by the terminal's latest report of it, is this pane's from its first event. Rex can take a sideways swipe
for its own gesture and send no ticks for it.

A gesture over a wide block is held until the fingers have moved 4 pt, then locked to one axis for the rest of it and
its momentum: sideways when its horizontal part is more than twice its vertical part. What it moved meanwhile is handed
out at once, so the lock eats nothing. Sideways, the block moves with the page's own models (`SidewaysMotion`): the
fingers and the system's momentum one to one, with no smoothing; past either end the page's rubber band curve, whose
dimension is 60 pt (the stretch rises ever more slowly and never reaches it), and the page's spring back (a critically
damped spring, ω = 18) when the fingers lift. Momentum that runs into an end bounces once: the block goes on at the
momentum's speed and the same spring brings it back; how far is the spring's travel at that speed through the rubber
band at half the dimension, so even a wild fling nudges under 30 pt past the end, and the rest of that momentum moves
nothing. A mouse drag on a wide diagram stretches the same way and its coast bounces the same way. Wheel ticks ease
three columns at a time with the page's wheel spring and stop at the ends. The stretch is shown by placing the block's
sliding picture further along, which holds just over 60 pt of the block's own background past each end (the padding column
beside a code block's strip, the page behind a diagram), so a stretch or a bounce is only placements too. At rest the
stretch is 0 and the picture hands back to the tiles at the block's offset as before. A block still bouncing or
springing back holds Rex's sidebar-swipe pause like the gesture that moved it.

The monitor only listens: it cannot keep an event from Rex. Rex acts on a two-finger sideways swipe first, to show or
hide its sidebar, so the viewer turns that gesture off where a sideways swipe means something to rexmd, and back on
elsewhere. It only ever switches `swipe` to `off` and back: with Option-Swipe or Off set, it does nothing. The pointer
is over the pane from the terminal's first mouse report; it has left once the system pointer is outside the pane's
rectangle, the same test the hover effects use, since the terminal reports nothing when the pointer leaves. Leaving the
pane, or another app coming to the front, turns the swipe back on at once.

Within the pane the pause is wanted only near a target (`SwipeScope`): a drawn diagram, wide or not, or a code block
whose widest line overhangs its box, in page coordinates and with a margin of half a text row, so the switch (0.1 to
0.3 s) is under way before the pointer gets there; or anywhere while the diagram viewer is open, or while a diagram is
held by the mouse. The page asks only the code boxes near the pointer for their rects (`swipeTargetRects`), and the
viewer asks again every frame from the system pointer's place, so a page that scrolls, reloads or is laid out again
under a still pointer counts too. Leaving a target turns the swipe back on only after 0.4 s, so moving to a neighbouring
target or across a gap doesn't switch twice. A trackpad gesture that begins while the pause is asked for holds it until
the gesture and its momentum end, then the 0.4 s run from there; a gesture whose end never arrives lets go after 2 s
without events. The switches run on a queue of their own, one at a time, the latest wish winning, so a frame never waits
for them.

Rex shows a notice for every action another program asks it for, but not for one run through AppleScript, which Rex
handles inside the app. So the viewer runs Rex's own setting action with `osascript`
(`tell application id "com.superlogical.rex" to perform "client.setting.interface.window.sidebar_swipe"`). AppleScript
passes the action no value, so each run steps the setting on, `swipe` to `option_swipe` to `off` and round again: a
pause runs it twice, a restore once. After each run the viewer reads the value Rex stores (`Workspace.sidebarSwipe` in
Rex's preferences, where Option-Swipe is written `optionSwipe`), waiting up to 1.5 s for it as Rex writes it a moment
later (usually within 0.3 s); it never runs the action more than three times for one switch. It never steps from a
setting it didn't make: a pause starts only from `swipe`, a restore only from `off`. When the value doesn't move it
stops on `swipe` or `off`, but not on `option_swipe`, which only its own steps lead to: it runs the action again
there. Before the first step it marks the shared record (below) `switching`, under the lock, and a switch that fails
leaves the mark. An `option_swipe` under a marked record is the guard's own, never the user's choice: the owner
finishes the pause, or the owner leaving, the helper or the next viewer to start turns it round to `swipe`. A marked
record over `swipe`, a step that may still land, is kept until its 3-second lease runs out.

No AppleScript `perform` ever runs while a detached window (a tab moved out to a window of its own) is in front: Rex
runs it "in the window you used last", and from a detached window any action, init.lua's or Rex's own, opens new
windows or panes. Each run's script first reads Rex's `current session`, which is missing with a detached window in
front and opens nothing, and answers `detached` instead of performing; the check and the action are one script, so
nothing comes in front between them. A detached window has no sidebar, so the guard isn't needed there: a pause is
skipped (the answer kept for 2 s, as the pointer asks again each second). A restore, of a pause made in a main window
before the user went to a detached one, is deferred with the record kept: the pane tries it again every second, and
the helper and the next viewer to start wait in the same way, looking every 3 seconds. After a minute of waiting a
restore goes through `rex api call client.perform` instead, which shows a notice but opens nothing, so the swipe isn't
left off while the user works in a detached window. A switch that meets a detached window after a step keeps the
`switching` mark, as above.

Earlier versions ran two init.lua actions from the key block. When AppleScript can't reach Rex (macOS denies it
Automation for Rex, say), the viewer falls back to `rex api call client.perform` with the setting action and the value,
which works but shows the notice, and needs no check, as it opens nothing. Nothing is run while Rex.app isn't running,
since `tell application` would launch it.

Several panes share one record, `~/Library/Application Support/rexmd/swipe-guard.json`: the setting to restore, the
process that owns the pause, and when it last confirmed the pointer was still over a target. Changes to it are made
under a lock (`swipe-guard.lock`) and written atomically. Moving from one pane straight to another hands the pause over
without turning the swipe on in between; only the owner turns it back on. The owner renews its confirmation once a
second. A pause whose owner has ended, or whose confirmation is more than 3 seconds old, is over: a detached helper
(`rexmd swipe-watchdog`, one at a time, started in its own session so closing the pane does not end it) checks once a
second, turns the swipe back on and exits; it also exits when there is no pause left. When Rex has quit with the swipe
off, the helper stays: every 3 seconds it only asks whether Rex.app runs (`NSRunningApplication`, which runs nothing
and never launches Rex). Once Rex is back it waits 2 seconds for Rex to start, then switches, retrying after 1, 2, 4
and 8 seconds for up to 30 seconds, and exits. After a day without Rex, or when Rex runs but can't be reached, the
record stays for the next viewer to start, or `rexmd doctor`, to finish. "Restore Sidebar Swipe (rexmd)" in Rex's
command palette turns the swipe back on by hand.

## Theme and live reload

- **Theme.** The viewer asks the terminal for its foreground, background and 16 ANSI colours (OSC 10, 11 and 4) when it
  starts and again once a second, and builds its theme from the answers.
- **Live reload.** A file watcher follows the file and the directories that lead to it, so an editor that writes a new
  file and renames it over the old one is followed; it also checks the path once a second.
- **Swapping pages.** A new theme or a changed file makes new pages, laid out in steps while the current page stays on
  screen, then swapped in with the reader's place kept, in one synchronized update.

## Opening from Rex

`rexmd setup` makes `rexmd-handler.app` the default app for Markdown files. When macOS asks it to open a file, the
handler looks up the app that sent the request: a request from Rex becomes `rexmd open`, which runs `rex run --split
right` with `rexmd view FILE` in the new pane; any other request goes to the app that handled Markdown before.

## Keeping Rex's key block current

The block `rexmd setup` writes into Rex's `init.lua` carries a stamp on its first line, `v<revision>-<hash>`: a
revision raised by hand whenever the block changes, and the first 12 hex digits of the SHA-256 of its body. Blocks
written before stamps existed have none and count as revision 0. At start, on the swipe guard's queue (so before its
first switch), a viewer compares the installed block with its own. The current block, a later revision, or no block at
all is left alone. Otherwise it parses the `rex.bind` and `rex.unbind` calls out of both blocks, ignoring spacing and
comments. If they are the same, only the block's own actions differ, so the viewer refreshes the block itself:

1. Under an exclusive lock on `key-block.lock` in the support directory, so panes starting together don't race, and
   only when `key-block.json` there shows no earlier try for this stamp.
2. It copies `init.lua` to `init.lua.rexmd-backup`, writes the new bytes, with only the marked block changed, to a
   temporary file beside the file `init.lua` points to (through a symlink when it is one), and renames it into place.
3. It runs `rex config reload` and asks `rex actions` for the two sidebar swipe actions.
4. If any step fails it writes the old bytes back and reloads again.

A block whose keys changed, a second block, or a failed refresh is left for `rexmd setup`, and the bar shows a faint
note. The outcome goes to `key-block.json`, so each rexmd version tries, and shows the note, once per machine.
Everything the viewer does is logged to `viewer.log`. `rexmd setup` and `rexmd uninstall` use the same backup and
symlink-aware write.

## Security

A document is untrusted input. What it can reach:

- **The Mermaid web view.** It is given a content rule list that blocks every load whatever its scheme, except `data:`
  and `blob:` URLs (the drawing script loads the SVG from a `blob:` URL). It loads one blank page with JavaScript from
  web content turned off, so inline handlers, `<script>` elements and `javascript:` URLs do nothing; only the scripts
  rexmd evaluates run. Its navigation delegate lets that one blank load through and cancels every navigation and
  response after it. Its data store is in memory, it has no message handlers and is never shown. Mermaid is set to
  `securityLevel: "stricter"` with `imageLabels` off: links and images keep only relative and `data:` URLs, and HTML
  in labels stays text. Mermaid 13 keeps these and its other `secure` keys (`linkSchemes`, `maxTextSize`, ...) out of
  reach of a diagram's `%%{init}%%` directive and front matter. The diagram's source and the configuration reach the
  drawing script as arguments of `callAsyncJavaScript`, never as script text, and only a PNG comes back.
- **Images.** Only local files are read; `http`, `https` and `data` sources are skipped, and size and pixel caps apply.
- **Links.** Nothing leaves the page without Cmd. `http`, `https` (with a host) and `mailto` URLs go to `rex open`;
  every other scheme is refused. A file is checked after its symbolic links are resolved: folders, packages, files
  with an execute bit, executables, scripts, installers and location files by type, and a list of launchable
  extensions by name, are refused. `rex open` runs in `/`, because Rex reads an argument that names a file in its
  working folder as that file, and a URL such as `https://host/x.command` could otherwise name a file a cloned
  repository holds. Commands are started with an argument list, never through a shell. The footer and the bar's path
  show control and invisible format characters percent-encoded.
- **Files written.** Logs (`viewer.log`, `input-trace.log`) are created with mode 0600, and each line is written with
  line breaks and invisible characters escaped, so a document cannot forge a line. Tiles go through POSIX shared
  memory named `/rexmd-<pid>-<n>`, created exclusively with mode 0600 and unlinked once the terminal has read them, on
  exit and in the crash handler.

## Performance limits

`scripts/e2e.sh` checks these limits on the real viewer in Rex, on a generated 50,000-line document for the large-file
rows:

| Measure | Limit |
| --- | --- |
| First paint after the pane has its real size | under 150 ms |
| First paint from the process start, in a pane that already has its size | under 150 ms |
| `G` on the large file, from the key to resting at the true end | under 6 s |
| Longest main-thread gap between frames while `G` runs on the large file | under 60 ms |
| Idle CPU over 10 s after the large file is laid out | under 5 % |
| Idle CPU over 10 s on a small document, with the loop resting | under 1 % |
| Resident memory after paging through the large file from top to end | under 400 MB |
| Median work per frame while paging through the large file | under 2 ms |
| 99th-percentile work per frame while paging through the large file | under 4 ms |
