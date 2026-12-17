import AppKit
import RexmdLayout
import RexmdTerminal

/// The viewer's selection state: the click run, the drag in progress, and the last copy.
struct SelectionTracker {
  var clicks = ClickCounter()
  /// The drag in progress, while the left button is held after a press on the page.
  var drag: SelectionDrag?
  /// The unit the drag grows by: characters, words (double click) or paragraphs (triple click).
  var unit = SelectionUnit.character
  /// The page the drag selects on; a drag ends when another page is shown.
  weak var page: Page?
  /// Where the pointer last was during the drag, in pane pixels, for scrolling while it is outside the page area.
  var pointer: (x: Int, y: Int)?
  /// The text of the last copy, for the debug state.
  var lastCopy: String?
  /// The longest frame while a drag was in progress, in seconds, for the debug state.
  var longestDragFrame = 0.0
  /// Frames while a drag was in progress, and those of them that took over 4 ms, for the debug state.
  var dragFrames = 0
  var slowDragFrames = 0
}

extension DebugState {
  /// Adds `viewer`'s selection, last copy and longest drag frame.
  @MainActor mutating func addSelection(_ viewer: Viewer) {
    selection = viewer.activePage?.selection.map { [$0.location, $0.length] }
    copiedText = viewer.selecting.lastCopy
    longestDragFrameMs = (viewer.selecting.longestDragFrame * 1000 * 100).rounded() / 100
    dragFrames = [viewer.selecting.dragFrames, viewer.selecting.slowDragFrames]
  }
}

/// Selecting text with the mouse and copying it.
extension Viewer {
  /// The page area's top and bottom, in pane pixels.
  private var pageArea: (top: Int, bottom: Int)? {
    guard let geometry else { return nil }
    let top = (geometry.firstPageRow - 1) * geometry.cellHeightPx
    return (top, top + geometry.viewHeightPx)
  }

  /// The character boundary under pane position (`x`, `y`), with `y` kept inside the page area.
  private func characterIndex(on page: Page, x: Int, y: Int) -> Int? {
    guard let area = pageArea, area.bottom > area.top else { return nil }
    let viewY = min(max(y, area.top), area.bottom - 1) - area.top
    return page.characterIndex(atX: Double(x), y: scroll.offset.rounded() + Double(viewY))
  }

  /// A press that missed the bar and the scrollbar: starts selecting on the page when it is in the page area. A single
  /// click clears any selection and starts a new one at the pointer; a double click selects the word, a triple click
  /// the paragraph.
  func selectionPress(x: Int, y: Int, at t: Double) {
    guard let page = activePage, let area = pageArea, y >= area.top, y < area.bottom,
      let index = characterIndex(on: page, x: x, y: y)
    else { return }
    let unit: SelectionUnit =
      switch selecting.clicks.press(x: x, y: y, at: t) {
      case 1: .character
      case 2: .word
      default: .paragraph
      }
    let pressed = page.range(of: unit, at: index)
    selecting.unit = unit
    selecting.page = page
    selecting.pointer = (x, y)
    selecting.drag = SelectionDrag(anchor: pressed, head: pressed)
    select(selecting.drag?.range, on: page)
  }

  /// Moves the drag's head to the pointer. Returns false when no selection drag is in progress.
  func selectionMove(x: Int, y: Int) -> Bool {
    guard selecting.drag != nil else { return false }
    guard let page = selecting.page, page === activePage else {
      endSelectionDrag()
      return false
    }
    selecting.pointer = (x, y)
    extendSelection(on: page, x: x, y: y)
    return true
  }

  func endSelectionDrag() {
    selecting.drag = nil
    selecting.pointer = nil
  }

  /// While a drag holds the pointer above or below the page area, scrolls the view a step and extends the selection to
  /// the text now at the edge. Called once a frame.
  func stepSelectionAutoscroll() {
    guard selecting.drag != nil, let pointer = selecting.pointer, let area = pageArea, let page = selecting.page,
      page === activePage
    else { return }
    let step = autoscrollStep(pointerY: pointer.y, viewTop: area.top, viewBottom: area.bottom)
    guard step != 0 else { return }
    let before = scroll.offset
    scroll.jump(to: scroll.clampedOffset + step, animated: false)
    guard scroll.offset != before else { return }
    // The reader moved the view: it is their place now.
    readerPlace.forget()
    extendSelection(on: page, x: pointer.x, y: pointer.y)
  }

  /// Records how long a frame took while a drag was in progress.
  func noteSelectionFrame(startedAt t: Double) {
    guard selecting.drag != nil else { return }
    let took = monotonicSeconds() - t
    selecting.longestDragFrame = max(selecting.longestDragFrame, took)
    selecting.dragFrames += 1
    if took > 0.004 { selecting.slowDragFrames += 1 }
  }

  private func extendSelection(on page: Page, x: Int, y: Int) {
    guard var drag = selecting.drag, let index = characterIndex(on: page, x: x, y: y) else { return }
    let head = page.range(of: selecting.unit, at: index)
    guard head != drag.head else { return }
    drag.head = head
    selecting.drag = drag
    select(drag.range, on: page)
  }

  /// Keys for the selection: `y` and Cmd-C copy it as plain text, `Y` copies its Markdown source, Escape clears it.
  /// Returns true when the key was one of these.
  func handleSelectionKey(_ key: Key) -> Bool {
    switch key {
    case .char("y"), .command("c"):
      copySelection(asSource: false)
      return true
    case .char("Y"):
      copySelection(asSource: true)
      return true
    case .escape:
      guard activePage?.selection != nil else { return false }
      clearSelection()
      return true
    default:
      return false
    }
  }

  /// Clears the shown page's selection and ends any drag.
  func clearSelection() {
    endSelectionDrag()
    guard let page = activePage, page.selection != nil else { return }
    select(nil, on: page)
  }

  /// Sets `page`'s selection and marks the tiles whose pixels change for redrawing.
  private func select(_ range: NSRange?, on page: Page) {
    let old = page.selection
    let new = range.flatMap { $0.length > 0 ? $0 : nil }
    guard old != new, let pageIndex = pages.firstIndex(where: { $0 === page }) else { return }
    page.selection = new
    invalidate(page.selectionChangeRects(from: old, to: new), pageIndex: pageIndex)
  }

  /// Writes the selection to the macOS pasteboard: as shown, or as the Markdown source lines it comes from.
  private func copySelection(asSource: Bool) {
    guard let page = activePage, let range = page.selection else { return }
    let text: String
    if asSource {
      guard let lines = page.sourceLines(for: range) else { return }
      text = sourceText(lines: lines, of: document.source)
    } else {
      text = page.plainText(for: range)
    }
    guard !text.isEmpty else { return }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    selecting.lastCopy = text
  }
}
