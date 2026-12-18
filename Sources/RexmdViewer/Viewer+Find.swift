import AppKit
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal

/// The viewer's find state: the field, and where the search stands on the page.
struct FindState {
  var field = FindField()
  /// Whether a search is on the page: the field is open with a query, or it was closed with Tab and its matches are kept.
  var isActive = false
  /// The page the search runs on and draws its matches on. A different shown page (the other mode, new text) starts the
  /// search again on it.
  weak var page: Page?
  /// Where the current match is chosen from once the search has found one there; nil once it is chosen.
  var anchor: FindAnchor?
  /// Whether the view goes to the match chosen from `anchor`: it does for a search the reader started or changed, not
  /// for one started again on a new page, where the reader's place stays.
  var revealsAnchor = true
  /// The source line of the current match, so a search started again on another page (the other mode, a reloaded file)
  /// puts its current match at the same place.
  var currentLine: Int?
  /// A match to scroll into view once the page is laid out through it.
  var pendingReveal: Int?
}

extension DebugState {
  /// Adds `viewer`'s find state.
  @MainActor mutating func addFind(_ viewer: Viewer) {
    findOpen = viewer.find.field.isOpen
    guard viewer.find.isActive || viewer.find.field.isOpen else { return }
    findQuery = viewer.find.field.query
    findStatus = viewer.findStatusText()
    if let page = viewer.activePage, page === viewer.find.page, let current = page.findCurrentIndex {
      let range = page.findMatch(current)
      findCurrent = [range.location, range.length]
    }
  }
}

/// Finding text on the page: Cmd-F and `/` open the field in the bar, typing searches as it goes, Enter and Shift-Enter
/// step through the matches and Escape clears them (`findCommand`). The matches are drawn in the page (Page+Find.swift).
extension Viewer {
  /// The search this long per frame: about a millisecond of the page's text, searched in windows.
  static let findBudget = Duration.milliseconds(1)

  // MARK: Keys

  /// A key for find. Returns whether find took it.
  func handleFindKey(_ key: Key) -> Bool {
    guard let command = findCommand(for: key, isOpen: find.field.isOpen, hasMatches: find.isActive) else { return false }
    switch command {
    case .open: openFind()
    case .type(let character): edit { $0.type(character) }
    case .delete(let deletion): edit { $0.delete(deletion) }
    case .paste:
      // Read, never written: the pasteboard is the reader's.
      if let text = NSPasteboard.general.string(forType: .string) { edit { $0.paste(text) } }
    case .next: step(forward: true)
    case .previous: step(forward: false)
    case .commit: commitFind()
    case .close: closeFind()
    }
    return true
  }

  private func edit(_ change: (inout FindField) -> Void) {
    let before = find.field.query
    change(&find.field)
    if find.field.query != before { queryChanged() }
  }

  // MARK: Opening and closing

  /// Opens the field. An earlier query stays, selected, and its search runs again if it is not on the shown page.
  func openFind() {
    guard isShowingPage else { return }
    find.field.open()
    guard !find.field.query.isEmpty else { return }
    if !find.isActive || find.page !== activePage { queryChanged() }
  }

  /// Closes the field and clears the matches. Also when a link is followed.
  func closeFind() {
    guard find.field.isOpen || find.isActive else { return }
    clearFindMatches()
    find.field.close()
    find.isActive = false
    find.anchor = nil
    find.currentLine = nil
    find.pendingReveal = nil
  }

  /// Closes the field and keeps the matches shown, for `n` and `N`; with nothing typed there is nothing to keep.
  private func commitFind() {
    guard !find.field.query.isEmpty else { return closeFind() }
    find.field.close()
  }

  private func clearFindMatches() {
    guard let page = find.page, let index = pages.firstIndex(where: { $0 === page }) else { return }
    invalidate(page.clearFind(), pageIndex: index)
    find.page = nil
  }

  // MARK: Searching

  /// The query changed: searches the shown page again from the current match, or else from the top of the view.
  private func queryChanged() {
    guard let page = activePage, let index = pages.firstIndex(where: { $0 === page }) else { return }
    let current = page === find.page ? page.findCurrentIndex.map { page.findMatch($0).location } : nil
    let query = find.field.query
    invalidate(page.startFind(query: query, caseSensitive: find.field.caseSensitive), pageIndex: index)
    find.page = page
    find.pendingReveal = nil
    guard !query.isEmpty else {
      find.isActive = false
      find.anchor = nil
      find.currentLine = nil
      return
    }
    find.isActive = true
    find.anchor = .character(current ?? startCharacter(on: page))
    find.revealsAnchor = true
  }

  /// The character at the top of the view, where a search with no current match starts from.
  private func startCharacter(on page: Page) -> Int {
    page.characterIndex(atX: 0, y: scroll.clampedOffset + Double(geometry?.cellHeightPx ?? 0))
  }

  /// Once a frame while a search is on: starts it again on a page that replaced the one it was on (the other mode, a
  /// reloaded file, a new width), searches a little further, makes the current match once there is one to make, and
  /// scrolls to a match that waits for layout.
  func stepFind(at t: Double) {
    guard find.isActive, isShowingPage, let page = activePage, let pageIndex = pages.firstIndex(where: { $0 === page })
    else { return }
    if find.page !== page { restartFind(on: page, pageIndex: pageIndex) }
    invalidate(page.continueFind(budget: Self.findBudget), pageIndex: pageIndex)
    if let anchor = find.anchor {
      if let match = findMatchToSelect(on: page, from: anchor) {
        select(match, on: page, reveals: find.revealsAnchor)
      } else if page.isFindComplete {
        find.anchor = nil
      }
    }
    if let pending = find.pendingReveal, !readerPlace.isPending, !scroll.isAnimating,
      pending < page.findMatchCount, reveal(pending, on: page, at: t)
    {
      find.pendingReveal = nil
    }
  }

  /// The search moves to `page`: the matches drawn on the page it left, if that is still held (the other mode's), are
  /// cleared so that its cached tiles do not show them later. The current match is chosen again at the place the last
  /// one was.
  private func restartFind(on page: Page, pageIndex: Int) {
    if let old = find.page, let oldIndex = pages.firstIndex(where: { $0 === old }) {
      invalidate(old.clearFind(), pageIndex: oldIndex)
    }
    invalidate(page.startFind(query: find.field.query, caseSensitive: find.field.caseSensitive), pageIndex: pageIndex)
    find.page = page
    find.pendingReveal = nil
    find.anchor = find.currentLine.map { .line($0) } ?? .character(startCharacter(on: page))
    find.revealsAnchor = false
  }

  // MARK: Stepping

  /// Enter, Shift-Enter, `n` and `N`.
  private func step(forward: Bool) {
    guard find.isActive, let page = activePage, page === find.page else { return }
    guard let current = page.findCurrentIndex else {
      // Nothing chosen yet (the search has not reached the view): choose from the top of the view.
      if page.findMatchCount > 0 { find.anchor = .character(startCharacter(on: page)) }
      return
    }
    guard
      let next = steppedFindIndex(
        current: current, count: page.findMatchCount, isComplete: page.isFindComplete, forward: forward)
    else { return }
    select(next, on: page)
  }

  /// Makes match `index` current, and scrolls to it unless `reveals` is false.
  private func select(_ index: Int, on page: Page, reveals: Bool = true) {
    guard let pageIndex = pages.firstIndex(where: { $0 === page }), index < page.findMatchCount else { return }
    invalidate(page.setCurrentFindMatch(index), pageIndex: pageIndex)
    find.anchor = nil
    find.currentLine = page.sourceLine(ofCharacter: page.findMatch(index).location)
    guard reveals else { return }
    if reveal(index, on: page, at: monotonicSeconds()) {
      find.pendingReveal = nil
    } else {
      // Not laid out yet: the view goes to its block now and on to the match when layout reaches it.
      if let line = find.currentLine { scrollToPlace(SourceAnchor(line: line, fraction: 0)) }
      find.pendingReveal = index
    }
  }

  /// Scrolls so that match `index` shows, sideways in its code block first. Returns false when the match is not laid out.
  private func reveal(_ index: Int, on page: Page, at t: Double) -> Bool {
    guard let geometry, let pageIndex = pages.firstIndex(where: { $0 === page }) else { return true }
    if let sideways = page.revealFindMatchSideways(index) {
      invalidate(sideways.rects, pageIndex: pageIndex)
      showCodeIndicatorAfterScroll(of: sideways.block, on: page, at: t)
    }
    guard let line = page.lineExtent(at: page.findMatch(index).location) else { return false }
    if let target = offsetRevealingMatch(
      top: line.top, bottom: line.bottom, offset: scroll.clampedOffset, viewHeight: Double(geometry.viewHeightPx),
      margin: Double(3 * geometry.cellHeightPx))
    {
      cancelMotion()
      scroll.jump(to: target, animated: true)
    }
    return true
  }

  // MARK: The bar

  /// What the bar's find field shows while it is open.
  func barFind() -> BarFind? {
    guard find.field.isOpen else { return nil }
    return BarFind(query: find.field.query, status: findStatusText(), isSelected: find.field.isSelected)
  }

  /// The count as the bar shows it: `3 of 17`, `3 of 17+` while the page is still being searched, `No matches`.
  func findStatusText() -> String {
    let query = find.field.query
    guard let page = find.page, page === activePage else { return findStatus(query: query, matchCount: 0, current: nil, isComplete: false) }
    return findStatus(
      query: query, matchCount: page.findMatchCount, current: page.findCurrentIndex, isComplete: page.isFindComplete)
  }

  /// With the field closed and matches kept, the bar's note says where the current one is.
  var keptFindNote: String? {
    guard find.isActive, !find.field.isOpen else { return nil }
    let status = findStatusText()
    return status.isEmpty ? nil : status
  }
}
