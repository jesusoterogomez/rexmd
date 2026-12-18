import Foundation
import RexmdDocument
import RexmdLayout
import RexmdScroll

/// Following the terminal's theme and the file on disk, and replacing the pages when either changes.
extension Viewer {
  // MARK: Theme

  func queryTheme(at t: Double) {
    terminal.write(ThemeWatcher.query)
    themePoll.queried(at: t)
    themeAnswers.queried()
  }

  /// Applies a new theme once its query's answers are in, and asks for the colours again when `themePoll` says.
  func followTheme(at t: Double) {
    if let newTheme = pendingTheme, themeAnswers.settled(at: t) {
      pendingTheme = nil
      applyTheme(newTheme)
    }
    if themePoll.isDue(at: t) { queryTheme(at: t) }
  }

  /// Before the gate opens the pages are made again in `newTheme`; after, new pages replace the shown ones.
  private func applyTheme(_ newTheme: Theme) {
    guard newTheme != latest.theme else { return }
    guard geometry != nil else {
      theme = newTheme
      dropPreparedPages()
      return
    }
    var change = rebuildChange()
    change.theme = newTheme
    submit(change)
  }

  /// The latest content, again, for new pages in another theme or zoom. While a link's or history's pages are laid out,
  /// it is held behind them with their place and mode only until they are shown (`swapIn`); from then on the reader's
  /// own place counts, as they may scroll the new page before the rebuild is shown.
  private func rebuildChange() -> PageChange {
    var change = latest
    change.changedAt = monotonicSeconds()
    if changes.held == nil, incoming?.change.place != nil { change.followsNavigation = true }
    return change
  }

  // MARK: Zoom

  /// Zooms the page content (not the bar or the scrollbar) by `command` and shows the new level in the bar. New pages
  /// at the new zoom are laid out while the current ones stay on screen and replace them at the reader's place, as for
  /// a theme change; the selection, which belongs to the old pages, goes with them.
  func changeZoom(_ command: ZoomCommand) {
    let target = RexmdViewer.zoom(after: command, from: zoom)
    showNote(zoomLabel(target))
    guard target != zoom else { return }
    zoom = target
    submit(rebuildChange())
  }

  // MARK: File changes

  /// Reads and parses the file off the main thread. A change while that runs reads the file again afterwards.
  func fileChanged() {
    if unreadChangeAt == nil { unreadChangeAt = monotonicSeconds() }
    guard !isReloading, let changedAt = unreadChangeAt else { return }
    unreadChangeAt = nil
    isReloading = true
    let file = file
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let document = readDocument(at: file)
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.reloaded(document, from: file, changedAt: changedAt) }
      }
    }
  }

  /// The file `readFile` as read after a change that reached the viewer at `changedAt`; nil when it could not be read.
  /// A file the pane has moved on from (a link was followed meanwhile) is no longer the one shown: its text is left
  /// out.
  private func reloaded(_ newDocument: Document?, from readFile: URL, changedAt: Double) {
    isReloading = false
    if unreadChangeAt != nil { fileChanged() }
    guard readFile == latest.file else { return }
    guard let newDocument else {
      // Missing is newer than any change on its way: none of them ends it.
      fileMissing = true
      incoming?.change.endsMissing = false
      if var held = changes.held {
        held.endsMissing = false
        _ = changes.submit(held, whileReplacing: true)
      }
      return
    }
    if newDocument.source == latest.document.source {
      // The same text, as when a file comes back unchanged: nothing to make again.
      if incoming == nil {
        fileMissing = false
      } else if var held = changes.held {
        held.endsMissing = true
        _ = changes.submit(held, whileReplacing: true)
      } else {
        incoming?.change.endsMissing = true
      }
      return
    }
    guard geometry != nil else {
      document = newDocument
      fileMissing = false
      dropPreparedPages()
      return
    }
    submit(PageChange(document: newDocument, theme: latest.theme, endsMissing: true, changedAt: changedAt, file: readFile))
  }

  /// Shows `url` as the file the pane follows: the bar's path, where images are found from, and the file watcher. A
  /// change made since it was read is picked up by reading it once more.
  func adoptFile(_ url: URL) {
    guard url != file else { return }
    file = url
    shownPath = homeRelativePath(url.path, home: NSHomeDirectory())
    images = FileImageProvider(baseDirectory: url.deletingLastPathComponent())
    fileWatcher = FileWatcher(url: url) { [weak self] in self?.fileChanged() }
    fileChanged()
  }

  // MARK: Replacing the pages

  /// What new pages show: the text and theme, whether the text was read after the file was last found missing (so the
  /// swap ends `File not found`), when the change reached the viewer, and the file it is the text of. A link to another
  /// file also says where the new pages show (`place`, instead of the reader's own) and in which mode.
  struct PageChange {
    var document: Document
    var theme: Theme
    var endsMissing: Bool
    var changedAt: Double
    var file: URL
    var place: SourceAnchor?
    var mode: ViewMode?
    /// `place` and `mode` are those of the navigation being laid out when this change was made: they hold only until
    /// that navigation is shown.
    var followsNavigation = false

    init(
      document: Document, theme: Theme, endsMissing: Bool, changedAt: Double, file: URL, place: SourceAnchor? = nil,
      mode: ViewMode? = nil
    ) {
      self.document = document
      self.theme = theme
      self.endsMissing = endsMissing
      self.changedAt = changedAt
      self.file = file
      self.place = place
      self.mode = mode
    }
  }

  /// Pages made for a change. They are laid out while the shown pages stay on screen, and replace them once laid out
  /// through the reader's place.
  struct Incoming {
    var change: PageChange
    var place: SourceAnchor
    var pages: [Page?] = [nil, nil]
    var pacer = LayoutPacer()
  }

  /// Layout of an incoming page per frame: `LayoutScheduler`'s share while the reader waits, 6 ms less one 1.5 ms step,
  /// less whatever layout of the shown page the frame already did.
  static let incomingLayoutSeconds = LayoutScheduler.urgentSeconds - 0.0015

  /// The latest content: the change held, the one being laid out, or what is shown.
  var latest: PageChange {
    changes.held ?? incoming?.change
      ?? PageChange(document: document, theme: theme, endsMissing: false, changedAt: monotonicSeconds(), file: file)
  }

  /// Starts new pages for `change` now, or holds it until the replacement being laid out is shown.
  func submit(_ change: PageChange) {
    guard let start = changes.submit(change, whileReplacing: incoming != nil) else { return }
    incoming = Incoming(change: start, place: start.place ?? placeToKeep())
  }

  /// The place new pages keep: the place the reader wants, or else the view's. The view's is exact where the shown page
  /// is laid out at the view; otherwise (the view waiting for layout) it is the place incoming pages already keep, or an
  /// estimate, so taking it lays nothing out.
  func placeToKeep() -> SourceAnchor {
    readerPlace.current {
      let y = scroll.clampedOffset
      if let page = activePage, y < Double(page.laidOutHeightPx) { return SourceAnchor.capture(in: page, atY: y) }
      if let incoming { return incoming.place }
      if let page = activePage { return SourceAnchor(line: page.sourceLine(atY: y), fraction: 0) }
      return SourceAnchor(line: 1, fraction: -1)
    }
  }

  /// Lays out the incoming page for the shown mode for up to `layoutSeconds`, in steps paced as `LayoutScheduler` paces
  /// them while the reader waits (two thirds of the time at most), and swaps it in once it reaches the reader's place.
  func stepIncoming(at t: Double, layoutSeconds: Double) {
    guard var next = incoming, let geometry else { return }
    let shownMode = next.change.mode ?? mode
    let page =
      next.pages[shownMode.pageIndex]
      ?? makePage(
        shownMode, document: next.change.document, theme: next.change.theme,
        images: imageProvider(for: next.change.file))
    next.pages[shownMode.pageIndex] = page
    func reachesPlace(isAnimating: Bool = false) -> Bool {
      canSwapIn(
        placeEndY: page.y(forSourceLine: next.place.line + 1), viewHeightPx: geometry.viewHeightPx,
        laidOutHeightPx: page.laidOutHeightPx, isLayoutComplete: page.isLayoutComplete, isAnimating: isAnimating)
    }
    if !reachesPlace(), layoutSeconds > 0, next.pacer.mayRun(at: t) {
      let before = monotonicSeconds()
      var after = before
      repeat {
        page.continueLayout(budget: LayoutScheduler.stepBudget)
        after = monotonicSeconds()
      } while !reachesPlace() && after - before < layoutSeconds
      next.pacer.ran(frameTime: t, endedAt: after, took: after - before, costMultiple: 0.5)
    }
    incoming = next
    guard reachesPlace(isAnimating: scroll.isAnimating) else { return }
    // The reader may have scrolled the shown page meanwhile; a link or history says where the new page shows.
    if next.change.place == nil { next.place = placeToKeep() }
    incoming = next
    guard reachesPlace(isAnimating: scroll.isAnimating) else { return }
    swapIn(next)
  }

  /// Shows `next`'s pages in place of the current ones, at the reader's place, then starts any change held meanwhile.
  /// The frame drawn next makes every visible tile and the chrome in the new theme, and writes them with the deletes of
  /// the old tiles in one update.
  private func swapIn(_ next: Incoming) {
    incoming = nil
    deleteAllTiles()
    document = next.change.document
    theme = next.change.theme
    let isOtherFile = next.change.file != file
    // Sideways positions of code blocks belong to the file they were set in.
    if isOtherFile { codeScroll.carried = [:] } else { keepCodeOffsets() }
    adoptFile(next.change.file)
    if let target = next.change.mode { mode = target }
    pages = next.pages
    giveCodeOffsets(to: pages[ViewMode.preview.pageIndex])
    forgetLinkHover()
    if next.change.endsMissing { fileMissing = false }
    lastSwapMs = ((monotonicSeconds() - next.change.changedAt) * 1000).rounded()
    if let page = activePage {
      syncScrollBounds()
      // Shown within this page (a shorter page clamps it), but still the place the reader wants: a later, longer
      // version of the text brings them back to it.
      readerPlace.placed(next.place, pending: false)
      scroll.jump(to: next.place.y(in: page), animated: false)
      // Keeping the place is not the reader scrolling: no scrollbar flash.
      lastDrawnOffset = nil
    }
    if var held = changes.takeHeld() {
      // The navigation is shown: a rebuild made while it loaded shows at the reader's place from now on.
      if held.followsNavigation {
        held.place = nil
        held.mode = nil
        held.followsNavigation = false
      }
      submit(held)
    }
  }
}
