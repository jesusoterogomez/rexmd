# Using rexmd

- [Opening a file](#opening-a-file)
- [Keys](#keys)
- [Mouse and trackpad](#mouse-and-trackpad)
- [Selecting and copying](#selecting-and-copying)
- [Find](#find)
- [Links](#links)
- [Preview and raw](#preview-and-raw)
- [Zoom](#zoom)
- [Install and setup](#install-and-setup)
- [Rex key block](#rex-key-block)
- [Checking the installation](#checking-the-installation)
- [Uninstall](#uninstall)
- [Security](#security)
- [Troubleshooting](#troubleshooting)
- [Known limits](#known-limits)

## Opening a file

- Cmd+click a Markdown path in a Rex pane, after `rexmd setup`: rexmd opens in a split to the right of that pane.
- `rexmd open FILE` opens the viewer in a new pane split to the right of the focused pane.
- `rexmd view FILE` runs the viewer in the current pane.

A second file opened from the same Rex tab gets its own pane. The viewer reloads when the file changes on disk and
keeps the reader's place, and it follows the colours of the pane's Rex theme, including a switch between light and
dark while it is open.

rexmd renders headings, paragraphs, emphasis, strikethrough, inline code, links, lists, task lists, block quotes,
GitHub alerts, fenced code with syntax highlighting, Mermaid diagrams, tables, horizontal rules, footnotes, front matter
(YAML between `---` lines, TOML between `+++` lines) and local images (PNG, JPEG, SVG, and the first frame of a GIF).
Images are read from disk only: `http`, `https` and `data` images are not fetched.

It also renders the HTML that READMEs use, as GitHub does. Nothing in HTML is run or loaded: of a tag's attributes only
`href`, `alt` and `align` are read.

- **In text:** `<b>` and `<strong>` (bold), `<i>` and `<em>` (italic), `<s>`, `<del>` and `<strike>` (struck through),
  `<u>` and `<ins>` (underlined), `<code>`, `<kbd>` (a key), `<mark>` (a light highlight), `<small>`, `<sub>` and
  `<sup>`, `<br>` (a line break), and `<a href="…">`, a link that opens as a Markdown link does (see [Links](#links)).
  `<img>` shows its alt text; its image is not loaded. Tag names can be in any case.
- **Comments** (`<!-- -->`) are hidden, inside a paragraph and as a block of their own.
- **Wrappers:** an HTML block of `<p>`, `<div>`, `<center>`, `<picture>` and `<source>`, around the tags above, shows
  its content, with each `<p>` or `<div>` a paragraph of its own and `align="center"` centred. `<h1>` to `<h6>` are
  headings and `<hr>` a rule. Paragraphs and headings in Markdown between a centred `<div>` and its `</div>` are
  centred too. Text in an HTML block shows as written, entities decoded: Markdown is not read inside HTML, as on GitHub.
- **Details:** `<details>` is always open: its `<summary>` is a bold line, and its content follows.

Some things are shown as their source rather than rendered, so nothing in the file is hidden:

- **Other HTML** shows as written. An HTML block with any other tag (`<table>`, `<pre>`, `<span>`, `<script>`, `<form>`
  and so on), or a comment that is never closed, is in muted monospaced text, its long lines wrapped. In a paragraph,
  any other tag shows as text, and so does a tag whose closing tag is missing or out of order (`<b><i>x</b></i>` shows
  the `<i>` and `</i>`), so no text after it goes missing. Raw view shows every tag as written.
- **Math:** a paragraph of display math between `$$` shows its TeX in a code block, as a ```` ```math ```` fence does.
  Inline `$…$` math is left as text, so Markdown may still read a `*` or `_` in it as emphasis.
- **Control characters** show as their symbol (`␋`, `␌`, `␛` and so on), as in raw view. A tab in a paragraph is a
  space; a tab in a code block or raw HTML moves to the next multiple of four columns, and the copy button still
  copies the tab.

A paragraph that starts in a right-to-left script, such as Hebrew or Arabic, is set right to left and right-aligned.
Quotes and lists nested very deep stop indenting further once their text has half the column left.

A fenced block whose language is `mermaid` is drawn as its diagram, at its natural size, in the pane's theme colours. A
diagram that fits the column is centred in it; a wider one starts at the column's left edge and scrolls sideways like a
wide code block (see [Mouse and trackpad](#mouse-and-trackpad)), so its text stays readable, and can also be dragged
sideways with the mouse: the pointer shows an open hand over it and a closed hand while you drag, and a quick drag
coasts a little after you let go. A click on a diagram opens it in the [diagram viewer](#diagram-viewer). While a
diagram is being drawn the block is an empty box about its size; drawn diagrams are kept in `~/Library/Caches/rexmd`, so
a document opened again shows them at once. In raw mode the block shows its source. A diagram Mermaid cannot read shows
its source as code with its error on one line under it. If the Mermaid library is
missing from the install, the block stays as code with the note "Mermaid diagram: renderer not installed"; reinstall
rexmd (`brew reinstall rexmd`, or `scripts/install.sh` again) to put it back.

### Diagram viewer

A click on a diagram (press and release without dragging; a drag on a diagram that fits the column selects as usual, and
on a wider one moves it sideways), or on the expand button in its top-right corner, shows the diagram over the whole
page area at 100 %, the size the page draws it at: centred when it fits, otherwise from its top-left corner. The bar
stays. The page waits behind it, exactly where you left it.

- **Pan:** swipe on the trackpad in any direction, with momentum, or drag with the mouse (the pointer is an open hand
  over the diagram, and a closed hand while you drag). The mouse wheel moves it a step, sideways with Shift. The diagram
  stops a small margin past its edges, so it can't be lost.
- **Zoom:** Cmd-= and Cmd-- zoom in and out by steps, from 25 % to 400 %, keeping the middle of the view in place; Cmd-0
  fits the whole diagram in the view (never past 100 %). A very large diagram may stop short of 400 %. The `−` and `+`
  buttons in the pill at the bottom right, and the fit button beside them, do the same; the pill shows the zoom. Right
  after a zoom the diagram is a little soft, until it has been drawn again at the new size a moment later.
- **Close:** Escape, or the ✕ button at the top right. `r` closes it and switches to the raw source; a click on `raw`
  in the bar does too.
- **Reload:** when the file changes, the viewer stays on the same diagram, wherever it has moved, or on the edited one
  in its place; when the diagram is gone, the viewer closes.

## Keys

| Key | Action |
| --- | --- |
| `j`, Down | Scroll down three rows |
| `k`, Up | Scroll up three rows |
| Space, Page Down | Scroll down most of a screen |
| Shift-Space, `b`, Page Up | Scroll up most of a screen |
| `g`, Home | Jump to the top of the document |
| `G`, End | Jump to the end of the document |
| `r` | Switch between the rendered preview and the raw source |
| Cmd-F | Open [find](#find) |
| Enter, Shift-Enter | Next or previous match, while find is open (the panel's ▼ and ▲ buttons do the same) |
| Cmd-= or Cmd-+ | Zoom the page in one step (in the [diagram viewer](#diagram-viewer), the diagram) |
| Cmd-- | Zoom the page out one step (in the diagram viewer, the diagram) |
| Cmd-0 | Reset the zoom to 100 % (in the diagram viewer, fit the diagram in the view) |
| Cmd-C | Copy the selection as plain text |
| Cmd-A | Select the whole document |
| Escape | Close the diagram viewer; else close find (the panel's ✕ button does the same) and clear its matches; else clear the selection |
| Ctrl-C | Quit; a pane opened by rexmd closes with it |

`q` does nothing. Closing the pane in Rex also quits it.

Cmd-A, Cmd-F and the three zoom keys reach the viewer only through the [Rex key block](#rex-key-block)
that `rexmd setup` adds.

## Mouse and trackpad

- **Trackpad:** scrolls the page with the system's own distances and momentum, and stretches at the top and bottom
  edges while the fingers are down.
- **Mouse wheel:** scrolls the page one row per tick.
- **Wide code blocks and diagrams:** a code block with a line wider than its box, or a diagram wider than the column,
  scrolls sideways on its own. Swipe sideways on the trackpad, or turn the wheel with Shift held (or tilt it sideways),
  with the pointer over the block. A swipe that starts mostly up or down scrolls the page as usual. The trackpad moves
  the block with your fingers and the system's momentum; past either end it stretches a little, and springs back when
  you lift your fingers. Momentum that runs into an end bounces gently. The wheel moves it a few columns per tick with
  a short ease, and stops at the ends. A thin bar near the bottom of the block shows where it is while it scrolls, then
  fades. Each block keeps its place through zoom, resize and reload; a block whose code a reload changed starts again
  at its left edge.
- **Dragging a wide diagram:** a diagram wider than the column also moves with a mouse drag: press on it and drag left
  or right, and it follows the pointer; moving up or down does nothing, and the page stays put. Past an end it
  stretches a little and springs back when you let go. Let go while still moving and it coasts a little further,
  bouncing gently at an end. The pointer is an open hand over such a diagram and a closed hand while you
  drag. Code blocks do not move with a drag: a drag in one selects its text. A drag that starts on a diagram never
  selects text; a drag that starts elsewhere selects as usual, across the diagram too. A click (press and release
  without moving) opens the [diagram viewer](#diagram-viewer). A diagram that fits the column selects like the text
  around it.
- **Copy button:** with the pointer over a code block, a small copy button shows in the block's top-right corner. A
  click copies the whole block, every line in full, without the fences, and the button reads `Copied` for a moment.
  The button stays at the corner of what you can see: it does not scroll sideways with the code, and a block that
  starts above the top of the page shows it at the top of the visible part. A click on it never selects text or moves
  the page.
- **Expand button:** with the pointer over a diagram, the same corner holds an expand button (two diagonal arrows)
  instead; a click opens the [diagram viewer](#diagram-viewer), as a click on the diagram itself does.
- **Scrollbar:** dragging the thumb moves the page; a click on the track beside the thumb jumps there.
- **View toggle:** a click on `raw` or `preview` in the bar switches the view. Hovering the toggle shows the `R` key
  cap, the key that switches too.
- **Links:** a click on a heading link scrolls to it; other links open with Cmd-click. The pointer over a link
  underlines it and shows where it leads in a small footer at the bottom-left of the page.
- **File path:** a Cmd-click on the file path in the bar reveals the file in Finder. Hovering the path says so in the
  footer; holding Cmd lights up the path and the footer's hint.
- **Pane divider:** dragging a Rex pane divider re-lays out the page while the divider moves.

### Rex's sidebar swipe pauses over rexmd

Rex shows or hides its sidebar on a two-finger sideways swipe (Settings, Sidebar Swipe Gesture). Rex acts on that swipe
before rexmd sees it, so it would toggle the sidebar instead of scrolling a wide code block or diagram sideways. So
rexmd turns the sidebar swipe off while the pointer is over:

- a Mermaid diagram, wide or not;
- a code block wider than the page, which scrolls sideways;
- the diagram viewer, anywhere in the pane, while it is open.

Everywhere else in the pane (text, headings, tables, the bar, the find panel) the swipe shows or hides the sidebar as
usual. rexmd turns it back on when the pointer leaves those places, when it leaves the pane, when Rex is no longer the
app in front, or when the viewer quits. The rest of Rex keeps your setting.

- It turns it back on about 0.4 seconds after the pointer leaves a diagram or code block, so moving to a neighbouring
  one doesn't switch it twice. It never does so in the middle of a swipe that started over one: it waits until the
  swipe, and the scrolling that carries on after it, has ended. Dragging a diagram with the mouse counts as over it.
- It does this only when the setting is **Swipe**. With **Option-Swipe** or **Off** it changes nothing.
- The switch runs Rex's own setting action through AppleScript, and Rex shows nothing when it happens. If macOS
  doesn't allow the AppleScript (System Settings, Privacy & Security, Automation), rexmd switches another way, and Rex
  shows a short notice each time.
- In a detached window (a tab moved out to a window of its own) the guard stays off: that window has no sidebar, so
  sideways swipes there scroll as they are. If you go to a detached window while the swipe is paused, rexmd turns it
  back on once a main window is in front again; after a minute in the detached window it turns it back on another way,
  with a short notice.
- Through AppleScript, Rex's setting action can only step to the next value, so rexmd passes Option-Swipe on the way
  to Off. If it ever stops there, rexmd finishes the pause, or turns the setting back to Swipe within a few seconds;
  it never leaves an Option-Swipe it made.
- If you change the setting yourself while it is paused, your choice stays.
- If a viewer stops without turning the swipe back on (killed outright, or frozen), a small background helper does it
  within about 3 seconds. If Rex quit while the swipe was off, the helper waits for you to open Rex again (it never
  opens Rex itself) and turns the swipe back on a few seconds after Rex starts. After a day without Rex it gives up,
  and the next rexmd to start, or `rexmd doctor`, does it.
- To turn the swipe back on by hand, run **Restore Sidebar Swipe (rexmd)** from Rex's command palette.
- `REXMD_SWIPE_GUARD=0` turns this off for viewers started with it set; the sidebar swipe then works over rexmd panes
  too, and sideways swipes in them toggle the sidebar.

## Selecting and copying

Drag over the text to select it. A double-click selects a word, a triple-click selects a paragraph, and a Shift-click
extends the selection to the pointer. Dragging near or past the top or bottom edge of the page scrolls it. In raw view
the line numbers are never selected. In a code block scrolled sideways, the selection moves with the code, and a copy
always holds whole lines, including the parts scrolled out of view.

| Key | Action |
| --- | --- |
| Cmd-C | Copy the selection as plain text; the bar shows `Copied` |
| Shift + Left or Right | Extend the selection by one character |
| Shift + Up or Down | Extend the selection by one line |
| Shift + Option + Left or Right | Extend the selection by one word |
| Shift + Option + Up or Down | Extend the selection by one paragraph |
| Shift + Cmd + Left or Right | Extend the selection to the start or end of the line |
| Shift + Cmd + Up or Down | Extend the selection to the start or end of the document |
| Cmd-A | Select the whole document |
| Escape | Clear the selection |

A copy that reaches past the part of a long document built so far waits for the rest to be built, a few milliseconds
a frame, while the bar shows `Copying…`.

## Find

Cmd-F opens a find panel at the top right of the page, just under the bar. It shows what you type, a caret, the count
(`3/17`, `3/120+` while the rest of a long document is still being searched, or `0/0` for no matches), and three
buttons: ▲ previous, ▼ next and ✕ close. Every match is highlighted in the page, the current one in the theme's accent
colour. Cmd-F while the panel is open selects the query again.

- **Searching:** the page updates as you type. The search ignores case until the query has a capital letter. Matches
  never cross a line break. Preview is searched as it is shown: `**bold**` is found as `bold`, and text inside tables
  and image descriptions is not searched. Raw is searched as written, without its line numbers.
- **Editing the query:** Backspace deletes a character, Option-Backspace a word, Cmd-Backspace or Ctrl-U everything,
  Cmd-V pastes the first line of the clipboard (find only reads the clipboard). Opening find again over an earlier
  query shows it selected, so typing replaces it.
- **Stepping:** Enter, or the ▼ button, goes to the next match; Shift-Enter, or ▲, to the previous, wrapping at the
  ends. The view scrolls to the match, keeping it a few rows from the edge and putting a far one in the middle. A match
  in a wide code block also scrolls the block sideways until it shows.
- **Closing:** Escape, or the ✕ button, closes the panel and clears the matches. Nothing is kept after closing. Clicks
  on the panel never reach the page: no selection starts and no link is followed.
- **Switching views:** `r` types into the field while it is open; click the toggle instead. The query carries over
  to the other view, which picks the match at the same place in the source.
- **Changes on disk:** when the file changes, the search runs again on the new text and keeps the match nearest the
  place it was.
- **Following a link:** closes find.
- **Large files:** the search runs a little each frame, so the viewer stays responsive; the count grows meanwhile.

## Links

A click on a link, pressed and released on the same link without a drag, follows it. A drag that starts on a link
selects text as anywhere else, and a double-click on a link selects a word. While the pointer is over a link, the link
is underlined and a faint footer at the bottom-left of the page area shows where it leads (the bar keeps the file
path); the footer moves to the bottom-right while the pointer is over its spot. Only a link within the page opens on a
plain click; the others need Cmd held at the press, and the footer adds `⌘-click to open` while the pointer is over
one.

- **Heading links:** `#heading` (and `file.md#heading` for the file shown) scrolls to that heading on a click, animated
  with the spring `g` and `G` use. Headings are found by their GitHub-style slug, so `## Getting started` is
  `#getting-started`. An anchor with no heading does nothing; the viewer log says so.
- **Markdown files:** Cmd-click on a relative link to another `.md` or `.markdown` file opens it in a new Rex pane
  beside this one, as `rexmd open` does, resolved from the folder of the file shown (`../` works). The page in this
  pane stays as it is. The new pane opens at the top of the file, whatever heading the link names. A plain click does
  nothing.
- **Web and mail links, and other files:** Cmd-click on an `http`, `https` or `mailto` URL, or on a file that is not
  Markdown, opens it through `rex open`, on the machine the Rex client runs on. When `rex` is missing or fails, macOS
  opens it here; a `rex open` still running after 10 seconds is stopped and logged, and the target is not opened a
  second time.
- **Refused links:** the bar says `Not opened` and the viewer log says why. A URL with any other scheme is refused
  (`javascript:`, `data:`, `file:` URLs to apps, `ssh:`, `smb:`, app schemes such as `vscode:` or `zoommtg:`), and so is
  a file that could run something: folders, apps and other packages, any file with an execute bit, scripts (`.sh`,
  `.command`, `.py`, `.js` and the like), installers and self-unpacking archives (`.pkg`, `.dmg`, `.xip`,
  `.mobileconfig`), certificates (`.cer`, `.p12`), launchers (`.terminal`, `.jnlp`, `.ps1`) and location files
  (`.webloc`, `.inetloc`, `.fileloc`). A symbolic link counts as the file it points at.
- **Missing files:** a link to a file that does not exist is refused the same way; the viewer log says which.

## Preview and raw

Preview is the rendered page. Raw is the Markdown source in a monospaced font with line numbers in a gutter; long lines
wrap, code included, and the wrapped rows start right of the gutter. Switching keeps the reader's place: the view opens
at the same source line in the other mode.

## Zoom

Cmd-=, Cmd-- and Cmd-0 step the page through 50, 67, 80, 90, 100, 110, 125, 150, 175, 200, 250 and 300 %. The bar
shows the new level for a moment. Zoom changes the page only; Rex's own font size stays as it is. While the
[diagram viewer](#diagram-viewer) is open the same keys zoom the diagram instead, and Cmd-0 fits it in the view.

## Install and setup

An install puts two things side by side: the `rexmd` command and `rexmd-handler.app`. Neither registers an app or
changes which app opens Markdown files.

- **Homebrew:** `brew install jesusoterogomez/tap/rexmd` installs a prebuilt rexmd for Apple silicon and Intel Macs.
  Both files go in the formula's `libexec`, and `rexmd` is linked into Homebrew's `bin`. `brew upgrade rexmd` updates
  it.
- **From source:** `scripts/install.sh` builds a release and copies both into `~/.local/bin`, replacing any earlier
  copies. It does not edit your `PATH`; it prints a hint when `~/.local/bin` is missing from it.

Install one or the other: when both are on your `PATH`, the one in the earlier directory runs.

`rexmd setup`, run from a Rex pane, makes cmd+click on a Markdown path in Rex open rexmd in a split beside the pane. It:

- copies the handler app to `~/Library/Application Support/rexmd/rexmd-handler.app` and registers it with macOS;
- records the app that opened Markdown files until now in `~/Library/Application Support/rexmd/config.json`, with the
  paths of `rex` and `rexmd` (when that app had recorded an earlier handler of its own, setup records that one);
- makes the handler app the default app for Markdown files;
- adds the [Rex key block](#rex-key-block) to Rex's `init.lua`.

The handler app sends Markdown files opened from Rex to rexmd, and sends every other open, for example from Finder, to
the recorded app. When the previous handler is an app with its own uninstall command, setup prints that command; it
does not touch that app or its files. Running setup again refreshes the handler app and the paths and keeps the
recorded app.

## Rex key block

Rex keeps Cmd-A for its own Select All, Cmd-F for its Find, and Cmd-=, Cmd-- and Cmd-0 for its font size, and a program
running in a pane cannot ask for them. `rexmd setup` therefore adds a block between
two marker lines to Rex's `init.lua` (`$REX_CONFIG`, else `$XDG_CONFIG_HOME/rex/init.lua`, else
`~/.config/rex/init.lua`). For each of those keys the block checks whether the pane's foreground process is `rexmd`: in
a rexmd pane it sends the key to the viewer; in every other pane it runs Rex's own action (Select All, Find, the font
size). A block left behind, for example after rexmd was deleted, changes
nothing outside rexmd panes. Setup replaces the block whole, so edits inside the markers are lost; a block an earlier
rexmd wrote, and any second rexmd block, is replaced too, leaving one. `rexmd uninstall` removes every rexmd block.

- **Cmd-F in other panes:** the block is written after any block already in the file, so its Cmd-F binding wins. In a
  rexmd pane it opens rexmd's find. In any other pane it runs md-viewer's find action (`md_viewer_find`) when
  md-viewer's block is in the file, and Rex's Find when it is not. Any other earlier Cmd-F binding is replaced by these.
  The block never edits another block. When a block that binds Cmd-F is added after rexmd's, its binding wins and Cmd-F
  stops reaching rexmd; run `rexmd setup` again.
- **Sidebar swipe actions:** the block also adds two actions with no key, "Pause Sidebar Swipe (rexmd)" and "Restore
  Sidebar Swipe (rexmd)". Both are in Rex's command palette; the second is the way to turn the swipe back on by hand.
  The viewer no longer needs them to [pause Rex's sidebar swipe](#rexs-sidebar-swipe-pauses-over-rexmd): it runs
  Rex's own setting action.
- **Reload:** setup and uninstall run `rex config reload` after changing the block, so the running Rex takes the
  change at once. When that fails they print the command to run by hand.
- **Safe writes:** before changing `init.lua`, setup, uninstall and the refresh below copy it to
  `init.lua.rexmd-backup` beside it (one copy, replaced each time), then replace it in one step. When `init.lua` is a
  symlink, the file it points to is changed and the link is kept.
- **After an upgrade:** an upgrade replaces only the program, so `init.lua` can still hold an earlier rexmd's block.
  The first viewer started in Rex after the upgrade compares the two. When they bind the same keys, it replaces the
  block itself, leaving the rest of the file exactly as it was, reloads Rex's config, and checks that Rex has the
  sidebar swipe actions; if anything fails it puts the old file back. When the keys differ, or the block is there twice,
  it changes nothing. Either way, when the block is left as it was, the bar shows a faint **Run rexmd setup to update
  Rex keys** for a few seconds, once per rexmd version. Run `rexmd setup` to bring the block up to date. A config with no
  rexmd block is never touched, and a block written by a newer rexmd is left alone. What the viewer did is in
  `viewer.log`.
- **Check:** `rexmd doctor` reports whether the current block is in `init.lua` (a block from an earlier rexmd, an
  edited block, or a second rexmd block counts as out of date) and whether Rex binds Cmd-A and Cmd-F to it. For an
  out-of-date block it says whether the next viewer refreshes it, a viewer's refresh failed, or the keys changed and
  it waits for `rexmd setup`.

## Checking the installation

```sh
rexmd doctor
```

`rexmd doctor` checks:

- **Installed files:** `rexmd-handler.app` is beside the `rexmd` that runs (behind Homebrew's link, beside the real
  file), and the Mermaid library is found.
- **Handler app:** it is installed, and it is the default app for Markdown files.
- **Rex path:** the `rex` path recorded by setup still works.
- **Key block:** the [Rex key block](#rex-key-block) is in Rex's `init.lua`, and `rex keymap` shows Cmd-A and Cmd-F
  bound to it. A failed line says to run `rexmd setup`, or `rex config reload` when the block is there but Rex has not
  read it.
- **Sidebar swipe:** whether rexmd [pauses Rex's sidebar swipe](#rexs-sidebar-swipe-pauses-over-rexmd), and whether a
  viewer has it paused now. When a viewer that is no longer running left it off, doctor turns it back on.
- **Trackpad:** the viewer receives trackpad scroll events. It asks you to scroll on the trackpad for a few seconds;
  this check is skipped when standard input is not a terminal.

Each line starts with `ok`, `FAIL` or `skip`, and a failed line says how to fix it. The command exits non-zero when any
line fails.

## Uninstall

```sh
rexmd uninstall
brew uninstall rexmd        # or, for a build from source: rm -rf ~/.local/bin/rexmd ~/.local/bin/rexmd-handler.app
rm -rf ~/Library/Caches/rexmd ~/Library/WebKit/rexmd
```

`rexmd uninstall` gives the Markdown default back to the app setup recorded (TextEdit when none was recorded or that app
is gone), but only while the rexmd handler app is still the default; when another app has become the default, it leaves
that app in place. It turns Rex's sidebar swipe back on if a viewer has it paused. It removes
`~/Library/Application Support/rexmd/`, which holds the handler app, `config.json` and
the logs, and takes the Rex key block out of `init.lua`. It leaves rexmd itself, which the second line removes, the
drawn Mermaid diagrams in `~/Library/Caches/rexmd` and WebKit's folder for the diagram web view,
`~/Library/WebKit/rexmd`, which the last line removes, and `init.lua.rexmd-backup`, the copy of
`init.lua` from before the block came out, which you can delete once Rex works as you want.

## Security

rexmd treats every document as untrusted, such as the README of a repository you just cloned.

- **No network.** The viewer never fetches anything: remote images are not loaded, and Mermaid diagrams are drawn in a
  web view that blocks every request and navigation and runs no script from the document. A diagram cannot ask for a
  remote image, follow a link or loosen Mermaid's settings with an `init` directive or front matter.
- **Links open only with Cmd,** and only web and mail links and files that cannot run anything (see [Links](#links)).
  The footer shows a link's destination with control characters and invisible characters, such as bidi overrides,
  percent-encoded, so a link cannot pass for another.
- **Nothing goes through a shell.** `rex` and the handler's commands are run with their arguments as a list.
- **Files rexmd writes** stay under `~/Library/Application Support/rexmd`, `~/Library/Caches/rexmd` and WebKit's
  `~/Library/WebKit/rexmd`. Logs are readable by you only and record file paths and link destinations, escaped, never
  document text. The input trace, which records what you type into find and paste, is written only when you turn it
  on ([Diagnostics](development.md#diagnostics)).

## Troubleshooting

- **Nothing is drawn.** The viewer waits for the pane's real size before it paints, and a pane that the Rex window is
  not showing never gets one. Bring the Rex window forward.
- **Errors.** Errors the viewer meets never appear on screen. They are written to
  `~/Library/Application Support/rexmd/viewer.log`, which the handler app shares; a log over 1 MB moves to
  `viewer.log.1`.
- **Trackpad scrolling feels like a mouse wheel.** Run `rexmd doctor`: when the native-scroll check fails, the viewer
  scrolls from Rex's wheel ticks alone.
- **Cmd+click opens another app.** Run `rexmd doctor` to see which app holds the Markdown default, then `rexmd setup`
  again from a Rex pane.
- **Cmd-A, Cmd-F or the zoom keys do nothing, or Rex's action, in a rexmd pane.** Check that the key
  block is in Rex's `init.lua`, and run `rexmd setup` again to restore it or bring it up to date.
- **Rex's sidebar swipe stays off.** Run **Restore Sidebar Swipe (rexmd)** from Rex's command palette, or run
  `rexmd doctor` with Rex running: it turns the swipe back on when no viewer holds it.
- **A key or click does nothing.** `REXMD_INPUT_TRACE=1 rexmd view FILE` logs everything the viewer receives to
  `~/Library/Application Support/rexmd/input-trace.log`. [Diagnostics](development.md#diagnostics) lists this and the
  other diagnostic settings.

## Known limits

- A table wider than the pane is fitted to its width, its cells wrapped; it does not scroll sideways. Each column keeps
  its longest word whole while the others have room to give; a table with too many columns breaks words.
- A link inside a table cell is drawn but does nothing when clicked.
- Links are not followed in raw view.
- An animated GIF shows its first frame only.
- The diagram viewer does not zoom with a trackpad pinch; use Cmd-= and Cmd-- or its buttons.
- Find does not look inside tables or image descriptions in preview, and does not search across line breaks.
- While find counts through a long document, stepping past the last match found stays there instead of wrapping.
