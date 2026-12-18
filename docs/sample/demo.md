# Reading Markdown in a terminal

rexmd draws a page as **real pixels** inside a Rex pane: *proportional* text, `inline code` and a thin strip that
shows how far you have read. It follows the pane's theme and reloads when the file changes.

## What it renders

- [x] Headings, lists and task lists
- [x] Highlighted code blocks
- [x] Tables and GitHub alerts
- [ ] Your own notes, next

```swift
struct Tile {
  let index: Int
  static let heightPx = 512

  /// The page rows this tile covers.
  var rows: Range<Int> { index * Self.heightPx ..< (index + 1) * Self.heightPx }
}
```

| Key | Action |
| --- | --- |
| Space, `b` | Scroll down or up most of a screen |
| `r` | Switch between preview and raw |
| Cmd-F | Find in the page |

> [!TIP]
> Cmd-click a link to open it; press `r` to see the Markdown source with line numbers.
