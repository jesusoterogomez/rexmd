import AppKit
import RexmdDocument
import RexmdLayout
import RexmdScroll

/// The viewer's link state: history, the link under the pointer, and a press waiting for its release.
struct LinkState {
  var history = NavigationHistory()
  var opener = LinkOpener.rex()
  /// The link the pointer is over, shown underlined, and the bar's text for it.
  var hovered: PageLink?
  var status: String?
  /// The pointer's last reported position and, by the system's account, where it was then: the terminal reports
  /// nothing once the pointer leaves the pane, so a pointer that moved with no report has left.
  var pointer: (x: Int, y: Int)?
  var screenLocation: CGPoint?
  /// The page and view offset the hover was last worked out for, so a frame looks again only when they changed.
  var basis: HoverBasis?
  /// A press on a link, waiting for the release that makes it a click.
  var press: LinkPress?
  /// A file for a link is being read.
  var isLoading = false
}

struct HoverBasis: Equatable {
  var page: ObjectIdentifier
  var offset: Int
}

/// Where a page opened by a link or by history is shown.
enum LinkLanding {
  /// At the heading with this slug, or the top when the file has none (or no slug is given).
  case heading(String?)
  case place(SourceAnchor)
}

/// Following links, hovering them, and going back and forward.
extension Viewer {
  // MARK: Hit-testing

  /// The link under pane position (`x`, `y`), nil when it is off the page area or not on a link.
  func pageLink(atX x: Int, y: Int) -> PageLink? {
    guard let geometry, let page = activePage, y >= geometry.viewTopPx, y < geometry.viewTopPx + geometry.viewHeightPx
    else { return nil }
    return page.link(atX: Double(x), y: scroll.offset.rounded() + Double(y - geometry.viewTopPx))
  }

  // MARK: Clicking

  /// A single click's press on the page: remembers a link under it, whose release (without a drag) follows it.
  func beginLinkPress(x: Int, y: Int, isSingleClick: Bool) {
    links.press = isSingleClick ? pageLink(atX: x, y: y).map { LinkPress(link: $0, x: x, y: y) } : nil
  }

  /// The button came up at (`x`, `y`): follows the link pressed when this is a click on it.
  func finishLinkPress(x: Int, y: Int) {
    guard let press = links.press else { return }
    links.press = nil
    let slop = max(2, Int((3 * scale).rounded()))
    guard isLinkClick(press: press, releaseX: x, releaseY: y, releasedOn: pageLink(atX: x, y: y), slopPx: slop) else {
      return
    }
    followLink(press.link)
  }

  /// Follows `link`: a jump within the page, another Markdown file in this pane, or something for Rex to open.
  func followLink(_ link: PageLink) {
    // The reader moves on: a search belongs to the page they leave.
    closeFind()
    let target = resolveLink(link.destination, relativeTo: file) { FileManager.default.fileExists(atPath: $0.path) }
    switch linkAction(for: target, shownFile: file) {
    case .nothing: break
    case .scrollToAnchor(let slug): jump(toAnchor: slug)
    case .scrollToTop: visit(place: SourceAnchor(line: 1, fraction: -1))
    case .openFile(let url, let anchor): open(url, landing: .heading(anchor), mode: nil, saved: nil)
    case .openExternally(let text): links.opener.open(text)
    case .refuse(let message): ViewerLog.write(message)
    }
  }

  // MARK: Hover

  /// A motion report with no button held, at (`x`, `y`): the link under the pointer is underlined and its destination
  /// shows in the bar.
  func updateLinkHover(x: Int, y: Int) {
    links.pointer = (x, y)
    links.screenLocation = NSEvent.mouseLocation
    links.basis = activePage.map { HoverBasis(page: ObjectIdentifier($0), offset: Int(scroll.offset.rounded())) }
    setHoveredLink(pageLink(atX: x, y: y))
  }

  /// Once a frame: looks for the link under the still pointer again when the page or the view's offset changed (a
  /// scroll, a new page), and drops the hover when the pointer left the pane without a report.
  func stepLinkHover() {
    guard selecting.drag == nil else { return }
    guard let pointer = links.pointer, isShowingPage, let page = activePage else {
      if links.hovered != nil { setHoveredLink(nil) }
      return
    }
    if let seen = links.screenLocation {
      let now = NSEvent.mouseLocation
      if abs(now.x - seen.x) > 2 || abs(now.y - seen.y) > 2 {
        links.pointer = nil
        links.screenLocation = nil
        setHoveredLink(nil)
        return
      }
    }
    let basis = HoverBasis(page: ObjectIdentifier(page), offset: Int(scroll.offset.rounded()))
    guard basis != links.basis else { return }
    links.basis = basis
    setHoveredLink(pageLink(atX: pointer.x, y: pointer.y))
  }

  /// Underlines `link` on the shown page and puts its destination in the bar; nil for none.
  func setHoveredLink(_ link: PageLink?) {
    guard link != links.hovered else { return }
    links.hovered = link
    links.status = link.map {
      linkStatusText(
        for: resolveLink($0.destination, relativeTo: file) { _ in true }, destination: $0.destination,
        home: NSHomeDirectory())
    }
    guard let page = activePage, let pageIndex = pages.firstIndex(where: { $0 === page }) else { return }
    let old = page.hoveredLink
    page.hoveredLink = link?.characters
    invalidate(page.linkChangeRects(from: old, to: link?.characters), pageIndex: pageIndex)
  }

  /// Forgets the hover and any press: the page it was on is going away.
  func forgetLinkHover() {
    links.hovered = nil
    links.status = nil
    links.basis = nil
    links.press = nil
  }

  // MARK: Going to places

  /// Where the reader is now, for history: the file and mode shown (or about to be), and the place in the text.
  private func historyEntry() -> HistoryEntry {
    let change = latest
    return HistoryEntry(file: change.file, mode: change.mode ?? mode, place: change.place ?? placeToKeep())
  }

  /// Jumps to the heading `slug` on this page, as a visit the reader can go back from. An unknown anchor does nothing
  /// but log.
  private func jump(toAnchor slug: String) {
    guard let line = document.headingLine(forAnchor: slug) else {
      ViewerLog.write("link to #\(slug): no heading with that anchor in \(file.path)")
      return
    }
    visit(place: SourceAnchor(line: line, fraction: 0))
  }

  /// Scrolls this page to `place`, as a visit.
  private func visit(place: SourceAnchor) {
    guard isShowingPage else { return }
    links.history.visit(leaving: historyEntry())
    scrollToPlace(place)
  }

  /// Scrolls the view, animated, to `place` when the page can be laid out through it within a frame's allowance;
  /// otherwise puts the view there at once by estimate, to be set exactly as layout reaches it.
  func scrollToPlace(_ place: SourceAnchor) {
    guard let page = activePage, let geometry else { return }
    cancelMotion()
    let viewHeight = geometry.viewHeightPx
    let isLaidOut = { self.placeIsLaidOut(place, on: page, viewHeightPx: viewHeight) }
    layOut(page, until: isLaidOut, forAtMost: Self.syncPlaceSeconds, clock: monotonicSeconds)
    guard isLaidOut() else {
      restore(place, on: page)
      return
    }
    syncScrollBounds()
    scroll.jump(to: place.y(in: page), animated: true)
  }

  /// Opens the Markdown file `url` in this pane, reading it off the main thread. The page it leaves is where back
  /// returns to; if the file cannot be read nothing changes. `saved` is the history to put back on failure (nil: the
  /// history as it is now, after recording this visit).
  private func open(_ url: URL, landing: LinkLanding, mode target: ViewMode?, saved: NavigationHistory?) {
    guard isShowingPage, !links.isLoading else { return }
    let before = links.history
    if saved == nil { links.history.visit(leaving: historyEntry()) }
    let undo = saved ?? before
    links.isLoading = true
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let read = readDocument(at: url)
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.opened(read, from: url, landing: landing, mode: target, undo: undo) }
      }
    }
  }

  private func opened(
    _ read: Document?, from url: URL, landing: LinkLanding, mode target: ViewMode?, undo: NavigationHistory
  ) {
    links.isLoading = false
    guard let read else {
      ViewerLog.write("link to \(url.path): cannot read the file")
      links.history = undo
      return
    }
    let place: SourceAnchor
    switch landing {
    case .place(let anchor): place = anchor
    case .heading(let slug):
      let line = slug.flatMap { read.headingLine(forAnchor: $0) }
      if let slug, line == nil { ViewerLog.write("link to \(url.path)#\(slug): no heading with that anchor; showing the top") }
      place = line.map { SourceAnchor(line: $0, fraction: 0) } ?? SourceAnchor(line: 1, fraction: -1)
    }
    submit(
      PageChange(
        document: read, theme: latest.theme, endsMissing: true, changedAt: monotonicSeconds(), file: url, place: place,
        mode: target))
  }

  // MARK: History

  func goBack() { move(.back) }
  func goForward() { move(.forward) }

  private enum Move { case back, forward }

  private func move(_ direction: Move) {
    guard isShowingPage, !links.isLoading else { return }
    let saved = links.history
    let current = historyEntry()
    let target =
      direction == .back ? links.history.goBack(leaving: current) : links.history.goForward(leaving: current)
    guard let target else { return }
    guard target.file == file, latest.file == file else {
      open(target.file, landing: .place(target.place), mode: target.mode, saved: saved)
      return
    }
    // The same file: the view moves, after a mode switch if the entry was in the other mode.
    if target.mode != mode, activePage != nil {
      switchMode(to: target.mode)
      if let page = activePage { restore(target.place, on: page) }
    } else {
      scrollToPlace(target.place)
    }
  }
}
