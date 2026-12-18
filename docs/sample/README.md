# A tour of rexmd

This page is a small Markdown document for trying rexmd. Open it with `rexmd view docs/sample/README.md` and scroll,
select, zoom and switch to the raw source as you read.

## Contents

1. [Reading the page](#reading-the-page)
2. [Text styles](#text-styles)
3. [Lists and tasks](#lists-and-tasks)
4. [Code](#code)
5. [Keys at a glance](#keys-at-a-glance)
6. [Quotes and alerts](#quotes-and-alerts)
7. [More pages](#more-pages)

## Reading the page

This page is open in rexmd, in a Rex pane. The trackpad scrolls it with the system's momentum, and
the bar at the top shows the file path, a `raw | preview` toggle and a thin strip for how far you have read.

Press `r` to see the Markdown source with line numbers, and `r` again to come back to the same place.

## Text styles

A paragraph can mix **strong text**, *emphasis*, ***both at once***, ~~struck-out words~~ and `inline code`.
Links such as [the second page](second-page.md) are drawn in the accent colour. A footnote sits at the end of the
page.[^live]

---

## Lists and tasks

Things rexmd follows while it is open:

- The file on disk
  - A save from an editor reloads the page
  - The reader's place is kept across the reload
- The pane's Rex theme
  - Light and dark
  - A switch between two dark themes
- The pane's size
  1. A new pane waits for its real size before the first paint
  2. Dragging a divider lays the page out again as it moves

A short checklist:

- [x] Open a Markdown file from Rex with cmd+click
- [x] Select a paragraph with a triple-click and copy it with Cmd-C
- [ ] Zoom to 150 % with Cmd-= and back with Cmd-0
- [ ] Read the [deep page](notes/deep-page.md)

## Code

Fenced code blocks are highlighted by language. Swift:

```swift
struct Tile {
  let index: Int
  static let heightPx = 512

  /// The page rows this tile covers.
  var rows: Range<Int> { index * Self.heightPx ..< (index + 1) * Self.heightPx }
}
```

Shell:

```sh
scripts/install.sh
rexmd setup
rexmd doctor
```

A `mermaid` block is drawn as its diagram, in this pane's colours; press `r` to see its source:

```mermaid
flowchart LR
  file[Markdown file] --> parse[Parse]
  parse --> layout[Lay out]
  layout --> tiles[Draw tiles]
  tiles --> pane[Rex pane]
  file -. changes .-> parse
```

## Keys at a glance

| Key | Action |
| --- | --- |
| Space, `b` | Scroll down or up most of a screen |
| `g`, `G` | Jump to the top or the end |
| `r` | Switch between preview and raw |
| Cmd-C | Copy the selection as plain text |
| Cmd-=, Cmd--, Cmd-0 | Zoom in, zoom out, reset the zoom |

## Quotes and alerts

> A block quote is drawn with a bar at its left edge.
>
> It can run over several paragraphs.

> [!TIP]
> GitHub alerts get their own colour and title. Press `G` to jump to the end of this page.

## More pages

- [Second page](second-page.md): headings, a table and a link back here.
- [Deep page](notes/deep-page.md): a page one folder down, linking up with `../`.

[^live]: rexmd reloads this page when the file changes, so you can edit it in another pane and watch.
