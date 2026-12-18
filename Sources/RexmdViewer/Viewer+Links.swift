import AppKit
import RexmdDocument
import RexmdLayout
import RexmdScroll

/// The viewer's link state: the link under the pointer, and a press waiting for its release.
struct LinkState {
  var opener = LinkOpener.rex()
  /// The link the pointer is over, shown underlined, and the link footer's destination text for it.
  var hovered: PageLink?
  var status: String?
  /// Whether the hovered link opens only with Cmd held (the link footer says so).
  var needsCommand = false
  /// The pointer's last reported position and, by the system's account, where it was then: the terminal reports
  /// nothing once the pointer leaves the pane, so a pointer that moved with no report has left.
  var pointer: (x: Int, y: Int)?
  var screenLocation: CGPoint?
  /// The page and view offset the hover was last worked out for, so a frame looks again only when they changed.
  var basis: HoverBasis?
  /// A press on a link, waiting for the release that makes it a click.
  var press: LinkPress?
}

struct HoverBasis: Equatable {
  var page: ObjectIdentifier
  var offset: Int
}

/// Following links and hovering them.
extension Viewer {
  // MARK: Hit-testing

  /// The link under pane position (`x`, `y`), nil when it is off the page area or not on a link.
  func pageLink(atX x: Int, y: Int) -> PageLink? {
    guard let page = activePage, let point = pagePoint(x: x, y: y) else { return nil }
    return page.link(atX: point.x, y: point.y)
  }

  // MARK: Clicking

  /// A single click's press on the page: remembers a link under it, whose release (without a drag) follows it. Whether
  /// Cmd is held is read now, at the press: a link that leaves the page opens only with it.
  func beginLinkPress(x: Int, y: Int, isSingleClick: Bool) {
    let command = NSEvent.modifierFlags.contains(.command)
    links.press = isSingleClick ? pageLink(atX: x, y: y).map { LinkPress(link: $0, x: x, y: y, command: command) } : nil
    if let link = links.press?.link, assumedAction(for: link).needsCommand {
      inputTrace?.note("press on a link that opens with Cmd, Cmd \(command ? "held" : "not held")")
    }
  }

  /// The button came up at (`x`, `y`): follows the link pressed when this is a click on it.
  func finishLinkPress(x: Int, y: Int) {
    guard let press = links.press else { return }
    links.press = nil
    let slop = clickSlopPx
    guard isLinkClick(press: press, releaseX: x, releaseY: y, releasedOn: pageLink(atX: x, y: y), slopPx: slop) else {
      return
    }
    followLink(press.link, command: press.command)
  }

  /// Follows `link`: a jump within the page, or, with Cmd held (`command`, as at the press), another Markdown file in a
  /// new pane or something for Rex to open. Without Cmd the latter do nothing.
  func followLink(_ link: PageLink, command: Bool) {
    let target = resolveLink(link.destination, relativeTo: file) { FileManager.default.fileExists(atPath: $0.path) }
    let action = linkAction(for: target, shownFile: file)
    guard clickFollows(action, command: command) else { return }
    // The reader moves on within the page: a search belongs to where they were.
    closeFind()
    switch action {
    case .nothing: break
    case .scrollToAnchor(let slug): jump(toAnchor: slug)
    case .scrollToTop: jump(toPlace:SourceAnchor(line: 1, fraction: -1))
    case .openInNewPane(let url): links.opener.openInNewPane(url)
    case .openExternally(let text): links.opener.open(text)
    case .refuse(let message):
      ViewerLog.write(message)
      showNote(linkRefusedNote)
    }
  }

  /// What a click on `link` would do, worked out without touching the disk: every file is taken to exist and none to
  /// be unsafe. For the footer's hint and the press's trace, which only need to know whether Cmd is wanted.
  private func assumedAction(for link: PageLink) -> LinkAction {
    linkAction(for: resolveLink(link.destination, relativeTo: file) { _ in true }, shownFile: file, inspect: { _ in nil })
  }

  // MARK: Hover

  /// A motion report with no button held, at (`x`, `y`): the link under the pointer is underlined and its destination
  /// shows in the link footer.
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
    if links.screenLocation != nil, !pointerStillOverPane() {
      links.pointer = nil
      links.screenLocation = nil
      setHoveredLink(nil)
      return
    }
    let basis = HoverBasis(page: ObjectIdentifier(page), offset: Int(scroll.offset.rounded()))
    guard basis != links.basis else { return }
    links.basis = basis
    setHoveredLink(pageLink(atX: pointer.x, y: pointer.y))
  }

  /// What the link footer shows now: the hovered link's destination and Cmd hint, or, over the file path in the bar,
  /// that a Cmd-click opens it in Finder; in a box at most 60 % of the pane's width. Nil (no footer) when neither is
  /// hovered, a notice replaces the page, or find is open.
  func footerSpecShown(notice: String?, paneWidthPx: Int) -> FooterSpec? {
    guard notice == nil, !find.field.isOpen else { return nil }
    if barPointer.hover == .path {
      return FooterSpec(
        destination: pathFooterText, hint: pathCommandHint, hintActive: NSEvent.modifierFlags.contains(.command),
        maxWidthPx: max(1, paneWidthPx * 6 / 10), theme: theme, scale: scale)
    }
    guard let destination = links.status, links.hovered != nil else { return nil }
    // Rex sends nothing for Cmd pressed alone, so it is read from the system while such a link is hovered: the hint
    // lights up while a click would open the link.
    return FooterSpec(
      destination: destination, hint: links.needsCommand ? linkCommandHint : nil,
      hintActive: links.needsCommand && NSEvent.modifierFlags.contains(.command),
      maxWidthPx: max(1, paneWidthPx * 6 / 10), theme: theme, scale: scale)
  }

  /// Underlines `link` on the shown page and keeps what the link footer says about it; nil for none.
  func setHoveredLink(_ link: PageLink?) {
    guard link != links.hovered else { return }
    links.hovered = link
    // A link under the pointer shows the pointing hand.
    setPointer(text: barPointer.overPage)
    links.needsCommand = link.map { assumedAction(for: $0).needsCommand } ?? false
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
    links.needsCommand = false
    links.basis = nil
    links.press = nil
  }

  // MARK: Going to places

  /// Jumps to the heading `slug` on this page. An unknown anchor does nothing but log.
  private func jump(toAnchor slug: String) {
    guard let line = document.headingLine(forAnchor: slug) else {
      ViewerLog.write("link to #\(slug): no heading with that anchor in \(file.path)")
      return
    }
    jump(toPlace: SourceAnchor(line: line, fraction: 0))
  }

  /// Scrolls this page to `place`, when a page is shown.
  private func jump(toPlace place: SourceAnchor) {
    guard isShowingPage else { return }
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

}
