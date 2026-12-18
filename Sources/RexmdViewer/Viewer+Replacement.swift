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
  }

  /// Applies a new theme once its query's answers are in, and asks for the colours again when `themePoll` says.
  func followTheme(at t: Double) {
    if let newTheme = pendingTheme, themePoll.settled(at: t) {
      pendingTheme = nil
      applyTheme(newTheme)
    }
    // A resting loop's frames may come up to its leeway late, so one up to that much early for the query counts.
    if themePoll.isDue(at: t + loop.rate.leeway) { queryTheme(at: t) }
  }

  /// Before the gate opens the pages are made again in `newTheme`; after, new pages replace the shown ones.
  private func applyTheme(_ newTheme: Theme) {
    guard newTheme != latest.theme else { return }
    guard geometry != nil else {
      theme = newTheme
      dropPreparedPages()
      return
    }
    var change = latest
    change.theme = newTheme
    submit(change)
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
    submit(latest)
  }

  // MARK: File changes

  /// Reads and parses the file off the main thread. A change while that runs reads the file again afterwards.
  func fileChanged() {
    hasUnreadChange = true
    guard !isReloading else { return }
    hasUnreadChange = false
    isReloading = true
    let file = file
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let document = readDocument(at: file)
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.reloaded(document) }
      }
    }
  }

  /// The file as read after a change; nil when it could not be read.
  private func reloaded(_ newDocument: Document?) {
    isReloading = false
    wake()
    if hasUnreadChange { fileChanged() }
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
    submit(PageChange(document: newDocument, theme: latest.theme, endsMissing: true))
  }

  // MARK: Replacing the pages

  /// What new pages show: the text and theme, whether the text was read after the file was last found missing (so the
  /// swap ends `File not found`).
  struct PageChange {
    var document: Document
    var theme: Theme
    var endsMissing: Bool
  }

  /// Pages made for a change. They are laid out while the shown pages stay on screen, and replace them once laid out
  /// through the reader's place.
  struct Incoming {
    var change: PageChange
    var place: SourceAnchor
    var pages: [Page?] = [nil, nil]
    var pacer = LayoutPacer()
  }

  /// Layout of an incoming page per frame 8 ms after the last (in proportion for frames further apart,
  /// `LayoutScheduler.frameShare`): `LayoutScheduler`'s share while the reader waits, 6 ms less one 1.5 ms step, less
  /// whatever layout of the shown page the frame already did.
  static let incomingLayoutSeconds = LayoutScheduler.urgentSeconds - 0.0015

  /// The latest content: the change held, the one being laid out, or what is shown.
  var latest: PageChange {
    changes.held ?? incoming?.change
      ?? PageChange(document: document, theme: theme, endsMissing: false)
  }

  /// Starts new pages for `change` now, or holds it until the replacement being laid out is shown.
  func submit(_ change: PageChange) {
    guard let start = changes.submit(change, whileReplacing: incoming != nil) else { return }
    incoming = Incoming(change: start, place: placeToKeep())
    wake()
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
    let page =
      next.pages[mode.pageIndex] ?? makePage(mode, document: next.change.document, theme: next.change.theme)
    next.pages[mode.pageIndex] = page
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
      next.pacer.ran(frameTime: t, endedAt: after, took: after - before, costMultiple: 0.5, frameSeconds: frameSeconds)
    }
    incoming = next
    guard reachesPlace(isAnimating: scroll.isAnimating) else { return }
    // The reader may have scrolled the shown page meanwhile.
    next.place = placeToKeep()
    incoming = next
    guard reachesPlace(isAnimating: scroll.isAnimating) else { return }
    swapIn(next)
  }

  /// Takes `change`'s text and theme for the pages about to replace the shown ones, keeping the code blocks' sideways
  /// positions.
  func take(_ change: PageChange) {
    keepCodeOffsets()
    followDiagramViewer(to: change.document, theme: change.theme)
    // The web view that draws diagrams is let go when the text no longer has one.
    if diagrams.hasRenderer, change.document.source != document.source,
      !MermaidDiagram.containsDiagram(change.document.blocks)
    {
      diagrams.releaseRenderer()
    }
    document = change.document
    theme = change.theme
    if change.endsMissing { fileMissing = false }
    forgetLinkHover()
  }

  /// Shows `next`'s pages in place of the current ones, at the reader's place, then starts any change held meanwhile.
  /// The frame drawn next makes every visible tile and the chrome in the new theme, and writes them with the deletes of
  /// the old tiles in one update.
  private func swapIn(_ next: Incoming) {
    incoming = nil
    deleteAllTiles()
    take(next.change)
    pages = next.pages
    giveCodeOffsets(to: pages[ViewMode.preview.pageIndex])
    if let page = activePage {
      syncScrollBounds()
      // Shown within this page (a shorter page clamps it), but still the place the reader wants: a later, longer
      // version of the text brings them back to it.
      readerPlace.placed(next.place, pending: false)
      scroll.jump(to: next.place.y(in: page), animated: false)
      // Keeping the place is not the reader scrolling: no scrollbar flash.
      lastDrawnOffset = nil
    }
    if let held = changes.takeHeld() { submit(held) }
  }
}
