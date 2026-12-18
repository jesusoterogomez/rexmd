import AppKit
import RexmdLayout
import RexmdTerminal

/// The viewer's selection state: its ends, the click run, the drag in progress, and copying.
struct SelectionTracker {
  /// The page the selection is on; it ends when another page is shown.
  weak var page: Page?
  /// The selection's fixed end and moving end, as character boundaries (`Page.documentEnd` for the end of the
  /// document). Equal when nothing is selected.
  var anchor = 0, focus = 0
  /// The page x that Shift-Up and Shift-Down keep; nil after any other move.
  var goalX: Double?
  var clicks = ClickCounter()
  /// The drag in progress, while the left button is held after a press on the page.
  var drag: SelectionDrag?
  /// The unit the drag grows by: characters, words (double click) or paragraphs (triple click).
  var unit = SelectionUnit.character
  /// Where the pointer last was during the drag, in pane pixels, for scrolling while it is outside the page area.
  var pointer: (x: Int, y: Int)?
  /// The system pointer's height on screen (points, up positive) when `pointer` was reported. The terminal may stop
  /// reporting once the pointer leaves the pane; the system pointer's movement since then extends `pointer`.
  var pointerScreenY: Double?
  /// Whether the left button was down, by the system's account, when the drag started. Only then does the system's
  /// button state end the drag, for a release outside the pane that the terminal never reports.
  var buttonSeenDown = false
  /// Whether the viewer has set the pointer to the text I-beam.
  var pointerIsText = false
  /// A copy waiting for the rest of the document to be built, and the page it is on.
  var pendingCopy: NSRange?
  /// Copies whose plain text is being made off the main thread.
  var copiesInFlight = 0
  /// The number of the latest copy asked for; only that copy reaches the pasteboard.
  var copyNumber = 0
  /// The bar's latest note (`Copied` after a copy, the zoom level after a zoom) and when it was given.
  var note: String?
  var notedAt: Double?
  /// The text of the last copy, for the debug state.
  var lastCopy: String?
  /// How long the last copy took from the key to the pasteboard, in seconds, for the debug state.
  var lastCopySeconds: Double?
  var copyRequestedAt: Double?
  /// The pasteboard copies go to: the general one, or the one `REXMD_PASTEBOARD` names (for tests).
  let pasteboard: NSPasteboard = ProcessInfo.processInfo.environment["REXMD_PASTEBOARD"].map {
    NSPasteboard(name: NSPasteboard.Name($0))
  } ?? .general
  /// The longest frame while a drag was in progress, in seconds, and the count of such frames and of those over 4 ms.
  var longestDragFrame = 0.0
  var dragFrames = 0
  var slowDragFrames = 0
  /// Drag frames in which the system pointer was the I-beam (`NSCursor.currentSystem`), whoever set it.
  var iBeamFrames = 0
}

/// What a key did to the selection.
enum SelectionKeyOutcome {
  /// Not a selection key.
  case notMine
  /// Handled.
  case done
  /// Handled; then do what this key does, as the selection's focus went to the document's end.
  case then(Key)
}

extension DebugState {
  /// Adds `viewer`'s selection, copying and drag measurements.
  @MainActor mutating func addSelection(_ viewer: Viewer, at t: Double) {
    selection = viewer.activePage?.selection.map { [$0.location, $0.length] }
    copiedText = viewer.selecting.lastCopy
    longestDragFrameMs = (viewer.selecting.longestDragFrame * 1000 * 100).rounded() / 100
    dragFrames = [viewer.selecting.dragFrames, viewer.selecting.slowDragFrames, viewer.selecting.iBeamFrames]
    barStatus = viewer.barStatus(at: t)
    zoom = viewer.zoom
    resizeFrames = viewer.resizeStats.summary
    tilesPartialWhole = [viewer.tilePainter.partialCount, viewer.tilePainter.wholeCount]
    keptTileBytes = viewer.tilePainter.keptBytes
    lastCopyMs = viewer.selecting.lastCopySeconds.map { ($0 * 1000).rounded() }
    pointerIsText = viewer.selecting.pointerIsText
  }
}

/// Selecting text with the mouse and the keyboard, and copying it.
extension Viewer {
  /// The page area's top and bottom, in pane pixels.
  private var pageArea: (top: Int, bottom: Int)? {
    guard let geometry else { return nil }
    let top = geometry.viewTopPx
    return (top, top + geometry.viewHeightPx)
  }

  /// The shown page's selection ends, or nil when it has none.
  private var currentEnds: (page: Page, anchor: Int, focus: Int)? {
    guard let page = activePage, page === selecting.page, page.selection != nil else { return nil }
    return (page, selecting.anchor, selecting.focus)
  }

  /// The character boundary under pane position (`x`, `y`), with `y` kept inside the page area.
  private func characterIndex(on page: Page, x: Int, y: Int) -> Int? {
    guard let area = pageArea, area.bottom > area.top else { return nil }
    let viewY = min(max(y, area.top), area.bottom - 1) - area.top
    return page.characterIndex(atX: Double(x), y: scroll.offset.rounded() + Double(viewY))
  }

  // MARK: Mouse

  /// A press that missed the bar and the scrollbar: starts selecting on the page when it is in the page area. A single
  /// click clears any selection and starts a new one at the pointer; a double click selects the word, a triple click
  /// the paragraph; a Shift-click extends the selection to the pointer.
  func selectionPress(x: Int, y: Int, shift: Bool, at t: Double) {
    guard let page = activePage, let area = pageArea, y >= area.top, y < area.bottom,
      let index = characterIndex(on: page, x: x, y: y)
    else { return }
    selecting.goalX = nil
    if shift, let ends = currentEnds {
      selecting.unit = .character
      startDrag(on: page, x: x, y: y, drag: SelectionDrag(
        anchor: NSRange(location: ends.anchor, length: 0), head: NSRange(location: index, length: 0)))
      return
    }
    let clicks = selecting.clicks.press(x: x, y: y, at: t)
    let unit: SelectionUnit =
      switch clicks {
      case 1: .character
      case 2: .word
      default: .paragraph
      }
    let pressed = page.range(of: unit, at: index)
    selecting.unit = unit
    // A single click on a link, released without a drag, follows it; a drag from it selects text as anywhere else.
    beginLinkPress(x: x, y: y, isSingleClick: clicks == 1)
    startDrag(on: page, x: x, y: y, drag: SelectionDrag(anchor: pressed, head: pressed))
  }

  private func startDrag(on page: Page, x: Int, y: Int, drag: SelectionDrag) {
    notePointer(x: x, y: y)
    selecting.buttonSeenDown = NSEvent.pressedMouseButtons & 1 != 0
    selecting.drag = drag
    setPointer(text: true)
    setSelection(drag, on: page)
  }

  /// Moves the drag's head to the pointer. Returns false when no selection drag is in progress.
  func selectionMove(x: Int, y: Int) -> Bool {
    guard selecting.drag != nil else { return false }
    guard let page = selecting.page, page === activePage else {
      endSelectionDrag()
      return false
    }
    notePointer(x: x, y: y)
    setPointer(text: true, force: true)
    extendDrag(on: page, x: x, y: y)
    return true
  }

  private func notePointer(x: Int, y: Int) {
    selecting.pointer = (x, y)
    selecting.pointerScreenY = Double(NSEvent.mouseLocation.y)
  }

  func endSelectionDrag() {
    selecting.drag = nil
    selecting.pointer = nil
    selecting.pointerScreenY = nil
    selecting.buttonSeenDown = false
    DirectPointer.shared?.release()
    // The pointer is most likely still over the page, where the I-beam belongs; the next motion report corrects it.
    setPointer(text: barPointer.overPage)
  }

  /// While a drag holds the pointer within a line of the page area's top or bottom edge, or beyond it, scrolls the view
  /// a step and extends the selection to the text now at the edge. Runs on the frame timer, so scrolling goes on with
  /// no further reports from the terminal; the system pointer's movement since the last report says how far out it is.
  /// A release outside the pane, which the terminal does not report, ends the drag. Also carries on a copy waiting for
  /// the document to be built. Called once a frame.
  func stepSelectionAutoscroll() {
    stepPendingCopy()
    checkBarPointerLeft()
    stepLinkHover()
    guard selecting.drag != nil, let pointer = selecting.pointer, let area = pageArea, let geometry,
      let page = selecting.page, page === activePage
    else { return }
    if selecting.buttonSeenDown, NSEvent.pressedMouseButtons & 1 == 0 {
      endSelectionDrag()
      return
    }
    let moved = selecting.pointerScreenY.map { ($0 - Double(NSEvent.mouseLocation.y)) * scale } ?? 0
    let y = pointer.y + Int(moved.rounded())
    let step = autoscrollStep(pointerY: y, viewTop: area.top, viewBottom: area.bottom, margin: geometry.cellHeightPx)
    guard step != 0 else { return }
    let before = scroll.offset
    scroll.jump(to: scroll.clampedOffset + step, animated: false)
    guard scroll.offset != before else { return }
    // The reader moved the view: it is their place now.
    readerPlace.forget()
    extendDrag(on: page, x: pointer.x, y: y)
  }

  /// Records how long a frame took while a drag was in progress.
  func noteSelectionFrame(startedAt t: Double) {
    guard selecting.drag != nil else { return }
    let took = monotonicSeconds() - t
    selecting.longestDragFrame = max(selecting.longestDragFrame, took)
    selecting.dragFrames += 1
    if took > 0.004 { selecting.slowDragFrames += 1 }
    // Rex sets its own pointer on every mouse move, so the direct route sets the I-beam again each frame.
    DirectPointer.shared?.showIBeam()
    // Asking the system for its pointer is not free: only for the debug state, the one reader of the count.
    if isWritingDebugState, DirectPointer.systemPointerIsIBeam() { selecting.iBeamFrames += 1 }
  }

  private func extendDrag(on page: Page, x: Int, y: Int) {
    guard var drag = selecting.drag, let index = characterIndex(on: page, x: x, y: y) else { return }
    let head = page.range(of: selecting.unit, at: index)
    guard head != drag.head else { return }
    drag.head = head
    selecting.drag = drag
    setSelection(drag, on: page)
  }

  /// The text I-beam over the page and while a selection drag is in progress, the default pointer elsewhere (OSC 22).
  /// `force` sends it again even when unchanged, as on every motion report of a drag, in case the terminal reset it.
  func setPointer(text: Bool, force: Bool = false) {
    guard force || selecting.pointerIsText != text else { return }
    selecting.pointerIsText = text
    terminal.write(TerminalModes.pointerShape(text ? .text : .default))
  }

  // MARK: Keys

  /// Keys for the selection (`selectionKeyCommand`): Shift with the arrows extends it, Cmd-A selects all, Cmd-C copies,
  /// Escape clears.
  func handleSelectionKey(_ key: Key) -> SelectionKeyOutcome {
    guard let command = selectionKeyCommand(key) else { return .notMine }
    switch command {
    case .copy:
      copySelection()
    case .clear:
      guard activePage?.selection != nil else { return .notMine }
      clearSelection()
    case .selectAll:
      guard let page = activePage else { return .done }
      selecting.goalX = nil
      setEnds(on: page, anchor: page.documentStart, focus: Page.documentEnd)
    case .extend(let step):
      guard let page = activePage else { return .done }
      var ends = currentEnds.map { ($0.anchor, $0.focus) } ?? {
        // No selection: start from the top-left of the text in view.
        let origin = characterIndex(on: page, x: 0, y: pageArea?.top ?? 0) ?? 0
        selecting.goalX = nil
        return (origin, origin)
      }()
      ends.1 = page.moved(ends.1, by: step, goalX: &selecting.goalX)
      setEnds(on: page, anchor: ends.0, focus: ends.1)
      if ends.1 >= Page.documentEnd { return .then(.end) }
      reveal(ends.1, on: page)
    }
    return .done
  }

  /// Scrolls the view, animated, to show the line holding boundary `index`.
  private func reveal(_ index: Int, on page: Page) {
    guard let geometry, let line = page.lineExtent(at: index),
      let target = offsetRevealing(
        top: line.top, bottom: line.bottom, offset: scroll.clampedOffset, viewHeight: Double(geometry.viewHeightPx),
        margin: Double(geometry.cellHeightPx))
    else { return }
    cancelMotion()
    scroll.jump(to: target, animated: true)
  }

  /// Keeps the selection when `old` is replaced by `new`, a page of the same text at another width: a selection is a
  /// range of characters, and the text's characters do not depend on the width. The new page has no tiles yet, so
  /// nothing needs redrawing.
  func carrySelection(from old: Page?, to new: Page) {
    guard let old, old === selecting.page, let range = old.selection else { return }
    new.selection = range
    selecting.page = new
  }

  /// Clears the shown page's selection and ends any drag.
  func clearSelection() {
    endSelectionDrag()
    selecting.pendingCopy = nil
    guard let page = activePage, page.selection != nil else { return }
    selecting.goalX = nil
    setEnds(on: page, anchor: selecting.focus, focus: selecting.focus)
  }

  // MARK: Model

  private func setSelection(_ drag: SelectionDrag, on page: Page) {
    let ends = drag.ends
    setEnds(on: page, anchor: ends.anchor, focus: ends.focus)
  }

  /// Sets the selection's ends on `page` and marks the tiles whose pixels change for redrawing.
  private func setEnds(on page: Page, anchor: Int, focus: Int) {
    selecting.page = page
    selecting.anchor = anchor
    selecting.focus = focus
    let old = page.selection
    let new = selectionRange(anchor: anchor, focus: focus)
    guard old != new, let pageIndex = pages.firstIndex(where: { $0 === page }) else { return }
    page.selection = new
    invalidate(page.selectionChangeRects(from: old, to: new), pageIndex: pageIndex)
  }

  // MARK: Copying

  /// What the bar's note says at time `t`: copying in progress, `Copied`, or a zoom level.
  func barStatus(at t: Double) -> String? {
    barNote(
      isCopying: selecting.pendingCopy != nil || selecting.copiesInFlight > 0, note: selecting.note,
      notedAt: selecting.notedAt, now: t)
  }

  /// Shows `text` in the bar's note for a moment.
  func showNote(_ text: String) {
    selecting.note = text
    selecting.notedAt = monotonicSeconds()
  }

  /// Puts the selection on the pasteboard as plain text. A selection reaching past the built text waits for the rest
  /// to be built, a few milliseconds a frame (`stepPendingCopy`), while the bar says `Copying…`.
  private func copySelection() {
    guard let page = activePage, let range = page.selection else { return }
    selecting.copyRequestedAt = monotonicSeconds()
    if range.upperBound > page.builtCharacters, !page.isFullyBuilt {
      selecting.page = page
      selecting.pendingCopy = range
      return
    }
    makeCopy(page.plainTextJob(for: range))
  }

  /// Builds more of the page a copy waits for, and copies once it is whole.
  private func stepPendingCopy() {
    guard let range = selecting.pendingCopy else { return }
    guard let page = selecting.page, page === activePage else {
      selecting.pendingCopy = nil
      return
    }
    guard page.continueBuilding(budget: Self.copyBuildBudget) else { return }
    selecting.pendingCopy = nil
    makeCopy(page.plainTextJob(for: range))
  }

  /// The building a waiting copy does per frame.
  static let copyBuildBudget = Duration.milliseconds(4)
  /// Selections longer than this many characters get their plain text made off the main thread.
  static let copyOffMainCharacters = 50_000

  /// Makes the plain text of `job` and puts it on the pasteboard: at once for a short selection, off the main thread
  /// for a long one (the bar says `Copying…` meanwhile).
  /// Copies finish in the order they were asked for: a long copy made off the main thread that ends after a later copy
  /// is dropped, so the pasteboard keeps the latest selection.
  private func makeCopy(_ job: PlainTextJob) {
    selecting.copyNumber += 1
    let number = selecting.copyNumber
    guard job.count > Self.copyOffMainCharacters else {
      finishCopy(job.run())
      return
    }
    selecting.copiesInFlight += 1
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let text = job.run()
      let length = text.utf16.count
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self else { return }
          self.selecting.copiesInFlight -= 1
          guard number == self.selecting.copyNumber else { return }
          self.finishCopy(text, length: length)
        }
      }
    }
  }

  /// Puts `text` (`length` UTF-16 units when known) on the pasteboard.
  private func finishCopy(_ text: String, length known: Int? = nil) {
    guard !text.isEmpty else { return }
    selecting.pasteboard.clearContents()
    selecting.pasteboard.setString(text, forType: .string)
    showNote("Copied")
    let now = monotonicSeconds()
    let length = known ?? text.utf16.count
    selecting.lastCopy = length > 2000 ? "\(text.prefix(200))… (\(length) UTF-16 units)" : text
    selecting.lastCopySeconds = selecting.copyRequestedAt.map { now - $0 }
  }
}
