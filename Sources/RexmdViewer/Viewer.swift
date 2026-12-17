import AppKit
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal

/// `rexmd view FILE`: shows a Markdown file in the terminal pane it runs in, drawn with the kitty graphics protocol.
///
/// Row 1 is the bar (path, `raw | preview` toggle, progress strip); the rows below show the page as tiles, with an
/// overlay scrollbar. Nothing is painted until the pane has its real size (`StartupGate`). Every 8 ms a frame reads
/// the pane size, does any layout step due (`LayoutScheduler`), steps the scroll model, makes any missing visible tile
/// and writes one synchronized update, or nothing when nothing changed; idle frames prepare the next tile each way.
/// No frame lays out much of the page synchronously: tiles far below the laid-out part wait for budgeted layout, and a
/// mode switch or a new width lays out for at most `syncPlaceSeconds` (16 ms) at once, then lets budgeted layout reach
/// the reader's place (`readerPlace`).
///
/// The page follows the terminal's colours (`ThemeWatcher`) and the file on disk (`FileWatcher`). A new theme or a
/// changed file makes new pages, laid out a step at a time while the current ones stay on screen, and swapped in, with
/// the reader's place kept, in one synchronized update once laid out through that place.
@MainActor public final class Viewer {
  private let file: URL
  private let shownPath: String
  private var debugWriter: DebugStateWriter?
  private let terminal = TerminalSession()
  private var parser = InputParser()
  private var inputBuffer = [UInt8](repeating: 0, count: 65_536)
  private var gate = StartupGate()
  private var theme = Theme.fallbackDark
  private let highlights = HighlightStore()
  private let images: FileImageProvider
  private var document = Document(blocks: [], source: "", lineCount: 0)
  private var startTime: Double?

  // Geometry: nil until the gate opens.
  private var geometry: ViewerGeometry?
  private var scale = DisplayScale.fallback
  private var lastScaleCheck = -Double.infinity
  private var isMeasuringScale = false
  /// A scale measured off the main thread, applied by the next frame.
  private var measuredScale: Double?
  private var tooSmall = false

  // Pages, by `ViewMode.pageIndex`; built when first shown, for `pagesBuiltFor`.
  private var pages: [Page?] = [nil, nil]
  private var pagesBuiltFor: PageBuild?
  private var mode = ViewMode.preview
  private var scroll = ScrollModel()
  private var scheduler = LayoutScheduler(clock: monotonicSeconds)
  private var scrollbar = ScrollbarModel(scale: DisplayScale.fallback)
  private var scrollbarScale = DisplayScale.fallback
  private var chromeLayout: ChromeLayout?
  private var drag = ScrollbarDrag()

  // What the terminal holds.
  private var cache = TileCache(budgetBytes: Viewer.tileBudgetBytes, tileBytes: 1)
  /// Tile images placed by the last frame.
  private var placedTiles: Set<UInt32> = []
  /// Cached tiles on screen whose pixels changed (highlighting, images): made again under a new id when next placed.
  private var staleTiles: Set<TileKey> = []
  private var tileRetry = TileRetry()
  private var bar = ChromeSlot<BarSpec>()
  private var progress = ChromeSlot<ProgressSpec>()
  private var thumb = ChromeSlot<ThumbSpec>()
  private var nextImageID: UInt32 = 1
  /// Commands for the terminal not written yet: transmissions and deletes.
  private var pending = ""
  /// What the last frame placed; nil forces the next frame to place everything again.
  private var lastFrame: FrameKey?
  private var lastDrawnOffset: Int?
  /// When the last tick started.
  private var lastTickAt = -Double.infinity
  /// Whether the last tick started after the first paint, so the gap after it counts as a stall.
  private var lastTickWasPainted = false
  /// The display scale measured at launch, off the main thread, while the file is parsed.
  private let launchScale = LaunchScale()
  /// What the last tick found: a visible tile waiting for layout, and nothing to do but spare-time work.
  private var needsCatchUp = false
  private var lastTickWasIdle = false
  /// Keys, clicks or a gesture that moved the page came in since the last tick: its frame gets no idle layout.
  private var inputSinceLastTick = false
  /// The place the reader wants after a mode switch, a new width or new pages, kept until they scroll; possibly still
  /// waiting for budgeted layout to reach it on the shown page.
  private var readerPlace = ReaderPlace()

  // Theme and file following.
  private var themeWatcher = ThemeWatcher()
  private var themeAnswers = ThemeAnswers()
  private var themePoll = ThemePoll()
  /// When the first colour query was sent: the first paint waits from then.
  private var themeFirstQueriedAt = -Double.infinity
  /// A new theme from the terminal, waiting for the rest of its query's answers.
  private var pendingTheme: Theme?
  private var fileWatcher: FileWatcher?
  private var isReloading = false
  /// When the first change not read yet reached the viewer; nil when every change was read.
  private var unreadChangeAt: Double?
  /// Changes waiting for the replacement being laid out to be shown.
  private var changes = ReplacementQueue<PageChange>()
  /// The file is gone: the page area shows `File not found`.
  private var fileMissing = false
  /// The `File not found` text on screen, nil for none.
  private var shownNotice: String?
  /// Pages for a new theme or file, being laid out until they can replace the shown ones.
  private var incoming: Incoming?
  private var lastSwapMs: Double?

  // Input and diagnostics.
  private var monitor: NativeScrollMonitor?
  private var sources: [any DispatchSourceProtocol] = []
  private var nativeEventCount = 0
  private var firstPaintMs: Double?
  private var longestFrameGap = 0.0
  private var loggedHighlightError = false

  static let tileBudgetBytes = 64_000_000

  public init(file: URL, debugStatePath: String?) {
    self.file = file.standardizedFileURL
    shownPath = displayPath(self.file.path, home: NSHomeDirectory(), maxCharacters: Int.max)
    debugWriter = debugStatePath.map { DebugStateWriter(path: $0) }
    images = FileImageProvider(baseDirectory: self.file.deletingLastPathComponent())
  }

  /// Runs until `q`, Ctrl-C, SIGINT, SIGTERM, SIGHUP or the end of input, then restores the terminal and exits. A file
  /// that cannot be read exits with status 1 before touching the terminal.
  public func run() -> Never {
    startTime = processStartTime()
    let data: Data
    do {
      data = try Data(contentsOf: file)
    } catch {
      FileHandle.standardError.write(Data("rexmd: cannot read \(file.path): \(error.localizedDescription)\n".utf8))
      exit(1)
    }
    // Watched from right after the read, so no change after it is missed.
    fileWatcher = FileWatcher(url: file) { [weak self] in self?.fileChanged() }
    launchScale.start()
    terminal.enter()
    // Asked before parsing, so the colours are usually in before the gate opens.
    themeFirstQueriedAt = monotonicSeconds()
    queryTheme(at: themeFirstQueriedAt)
    startSignalSources()
    // The gate's wait starts now: the file is parsed, and the page built, while it waits for a stable size.
    _ = gate.observe(PaneSize.read(fd: STDOUT_FILENO), at: monotonicSeconds())
    document = parseMarkdown(data)

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let monitor = NativeScrollMonitor(scale: { [weak self] in self?.scale ?? DisplayScale.fallback }) {
      [weak self] event in self?.receive(event)
    }
    if !monitor.isInstalled {
      ViewerLog.write("the system-wide scroll monitor was not installed; scrolling follows wheel ticks only")
    }
    self.monitor = monitor
    startSources()
    tick()
    app.run()
    terminal.leaveAndExit()
  }

  // MARK: Run loop

  /// SIGINT, SIGTERM and SIGHUP are handled off the main thread, so they restore the terminal even while the main
  /// thread is busy.
  private func startSignalSources() {
    let terminal = terminal
    let queue = DispatchQueue(label: "rexmd.signals", qos: .userInteractive)
    for signalNumber in [SIGINT, SIGTERM, SIGHUP] {
      signal(signalNumber, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: queue)
      source.setEventHandler { terminal.leaveAndExit() }
      source.resume()
      sources.append(source)
    }
  }

  private func startSources() {
    let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
    input.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readInput() } }
    input.resume()
    let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
    timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
    timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
    timer.resume()
    sources += [input, timer]
  }

  private func readInput() {
    let count = inputBuffer.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
    if count < 0, errno == EINTR || errno == EAGAIN { return }
    guard count > 0 else { terminal.leaveAndExit() }
    for event in parser.feed(Array(inputBuffer[0..<count]), at: monotonicSeconds()) { handle(event) }
    if framesAfterInput(now: monotonicSeconds(), lastFrameAt: lastTickAt) { tick() }
  }

  /// One frame.
  private func tick() {
    let t = monotonicSeconds()
    if lastTickWasPainted { longestFrameGap = max(longestFrameGap, t - lastTickAt) }
    lastTickAt = t
    lastTickWasPainted = firstPaintMs != nil
    followTheme(at: t)
    if geometry == nil {
      let size = PaneSize.read(fd: STDOUT_FILENO)
      let opened = gate.observe(size, at: t)
      // The first paint waits a little for the terminal's colours, so that it is not painted in others.
      let waitingForTheme = waitsForTheme(isComplete: themeWatcher.isComplete, queriedAt: themeFirstQueriedAt, at: t)
      guard let opened, !waitingForTheme else {
        // A real size that has not settled yet: build the page for it now, so it is ready if the gate opens on it.
        if !waitingForTheme, let size, !size.isRexDefault, !ViewerGeometry(pane: size).isTooSmall {
          prepare(for: size, at: t)
        }
        writeDebugState(at: t)
        return
      }
      useLaunchScale(at: t)
      apply(opened)
    } else {
      // The display scale is measured off the main thread, as it can take tens of milliseconds, once a second.
      if t - lastScaleCheck >= 1, !isMeasuringScale {
        lastScaleCheck = t
        isMeasuringScale = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
          let measured = DisplayScale.measure()
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              self?.isMeasuringScale = false
              self?.measuredScale = measured
            }
          }
        }
      }
      var scaleChanged = false
      if let measuredScale {
        self.measuredScale = nil
        scaleChanged = measuredScale != scale
        scale = measuredScale
      }
      // A changed scale is handled exactly like a changed pane size.
      if let size = PaneSize.read(fd: STDOUT_FILENO), scaleChanged || size != geometry?.pane {
        apply(size)
      }
    }
    if !tooSmall, let geometry, let page = activePage {
      syncScrollBounds()
      // While `G` heads for the end, the end is where the reader wants to be.
      if scheduler.follower.isFollowing { readerPlace.forget() }
      // No idle layout of pages about to be replaced, nor in the frame that first shows input.
      let layoutStart = monotonicSeconds()
      scheduler.frame(
        page: page, other: pages[1 - mode.pageIndex], scroll: &scroll, viewHeightPx: geometry.viewHeightPx,
        needsCatchUp: needsCatchUp || readerPlace.isPending,
        isIdle: lastTickWasIdle && !scroll.isAnimating && incoming == nil && !inputSinceLastTick, at: t)
      settlePendingPlace()
      // Layout of incoming pages shares the frame's layout time with the shown page's, which comes first.
      stepIncoming(at: t, layoutSeconds: Self.incomingLayoutSeconds - (monotonicSeconds() - layoutStart))
      draw(at: t)
    }
    inputSinceLastTick = false
    terminal.write(pending)
    pending = ""
    writeDebugState(at: t)
  }

  /// Builds the page for `size` before the gate opens. Nothing is drawn.
  private func prepare(for size: PaneSize, at t: Double) {
    useLaunchScale(at: t)
    if pagesBuiltFor != PageBuild(widthPx: size.widthPx, scale: scale) { rebuildPages(widthPx: size.widthPx) }
  }

  /// Takes the scale measured at launch, the first time one is needed.
  private func useLaunchScale(at t: Double) {
    guard lastScaleCheck == -.infinity else { return }
    scale = launchScale.value()
    lastScaleCheck = t
  }

  // MARK: Size and pages

  /// Lays the viewer out for `size` and the current scale. A new width or scale rebuilds the pages, keeping the place.
  private func apply(_ size: PaneSize) {
    let newGeometry = ViewerGeometry(pane: size)
    let change = sizeChange(wasTooSmall: tooSmall, to: newGeometry)
    geometry = newGeometry
    tooSmall = newGeometry.isTooSmall
    pending += change.commands
    if change.placementsGone {
      placedTiles = []
      lastFrame = nil
      shownNotice = nil
    }
    if tooSmall {
      // Images stay for when the pane grows again.
      drag.release()
      return
    }
    if scrollbarScale != scale {
      scrollbar = ScrollbarModel(scale: scale)
      scrollbarScale = scale
    }
    chromeLayout = ChromeLayout(paneWidthPx: size.widthPx, cellHeightPx: newGeometry.cellHeightPx, scale: scale)
    scrollbar.paneWidthPx = size.widthPx
    scrollbar.trackTopPx = newGeometry.cellHeightPx
    scrollbar.trackHeightPx = newGeometry.viewHeightPx
    if pagesBuiltFor != PageBuild(widthPx: size.widthPx, scale: scale) { rebuildPages(widthPx: size.widthPx) }
    syncScrollBounds()
  }

  /// Makes the pages again for `widthPx` and the current scale, deleting every tile, and keeps the reader's place.
  private func rebuildPages(widthPx: Int) {
    // Taken without laying out the shown page, which is about to go.
    let anchor = activePage == nil ? nil : placeToKeep()
    // Pages on their way were made for the old width; the latest text and theme are taken now instead.
    if let latest = changes.takeHeld() ?? incoming?.change {
      document = latest.document
      theme = latest.theme
      if latest.endsMissing { fileMissing = false }
    }
    incoming = nil
    deleteAllTiles()
    pages = [nil, nil]
    pagesBuiltFor = PageBuild(widthPx: widthPx, scale: scale)
    cache = TileCache(budgetBytes: Self.tileBudgetBytes, tileBytes: widthPx * TileRasterizer.tileHeightPx * 4)
    let page = page(for: mode)
    guard let anchor else { return }
    restore(anchor, on: page)
  }

  /// Puts the view at `place` on `page`. Up to `syncPlaceSeconds` of layout runs at once, which is all a place near the
  /// laid-out part needs; a place further down is shown at its estimated position and set exactly by
  /// `settlePendingPlace` once budgeted layout reaches it, so no frame stalls for long.
  private func restore(_ place: SourceAnchor, on page: Page) {
    let viewHeight = geometry?.viewHeightPx ?? 0
    let isLaidOut = { self.placeIsLaidOut(place, on: page, viewHeightPx: viewHeight) }
    layOut(page, until: isLaidOut, forAtMost: Self.syncPlaceSeconds, clock: monotonicSeconds)
    syncScrollBounds()
    let exact = isLaidOut()
    readerPlace.placed(place, pending: !exact)
    scroll.jump(to: exact ? place.y(in: page) : place.estimatedY(in: page), animated: false)
  }

  /// Sets the pending place exactly once the shown page is laid out through it.
  private func settlePendingPlace() {
    guard readerPlace.isPending, let place = readerPlace.wanted, let page = activePage, let geometry,
      placeIsLaidOut(place, on: page, viewHeightPx: geometry.viewHeightPx)
    else { return }
    readerPlace.settled()
    let y = place.y(in: page)
    syncScrollBounds()
    scroll.jump(to: y, animated: false)
    // Keeping the place is not the reader scrolling: no scrollbar flash.
    lastDrawnOffset = nil
  }

  /// Whether `page` is laid out through `place` and a view below it, so the place is exact and its tiles drawable.
  private func placeIsLaidOut(_ place: SourceAnchor, on page: Page, viewHeightPx: Int) -> Bool {
    canSwapIn(
      placeEndY: page.y(forSourceLine: place.line + 1), viewHeightPx: viewHeightPx,
      laidOutHeightPx: page.laidOutHeightPx, isLayoutComplete: page.isLayoutComplete, isAnimating: false)
  }

  /// The layout a mode switch or a new width may do at once, before the rest goes to budgeted steps.
  static let syncPlaceSeconds = 0.016

  /// Ends what moves the view on its own (following the end, a pending place): the reader scrolled, so the view is
  /// their place now.
  private func cancelMotion() {
    scheduler.follower.cancel()
    readerPlace.forget()
    inputSinceLastTick = true
  }

  /// Deletes every tile image and forgets what the terminal shows of the page.
  private func deleteAllTiles() {
    for id in cache.removeAll() { pending += Kitty.deleteImage(id: id) }
    placedTiles = []
    staleTiles = []
    tileRetry.removeAll()
    lastFrame = nil
    needsCatchUp = false
  }

  /// Forgets pages built before the gate opened, so they are built again: nothing is on screen yet.
  private func dropPreparedPages() {
    pages = [nil, nil]
    pagesBuiltFor = nil
  }

  private var activePage: Page? { pages[mode.pageIndex] }

  /// The page for `mode`, built now when it is not yet.
  private func page(for mode: ViewMode) -> Page {
    if let page = pages[mode.pageIndex] { return page }
    let page = makePage(mode, document: document, theme: theme)
    pages[mode.pageIndex] = page
    return page
  }

  /// A page of `document` in `theme` for the pages' width and the current scale.
  private func makePage(_ mode: ViewMode, document: Document, theme: Theme) -> Page {
    let widthPx = pagesBuiltFor?.widthPx ?? geometry?.pane.widthPx ?? 1
    let metrics = LayoutMetrics(widthPx: widthPx, scale: scale, zoom: 1)
    let page: Page
    switch mode {
    case .preview:
      page = Page(preview: document, theme: theme, metrics: metrics, images: images, highlights: highlights)
    case .raw:
      page = Page(raw: document, theme: theme, metrics: metrics)
    }
    page.onHighlightsReady = { [weak self, weak page] in
      guard let self, let page else { return }
      highlightsReady(on: page)
    }
    page.onImagesReady = { [weak self, weak page] in
      guard let self, let page else { return }
      imagesReady(on: page)
    }
    return page
  }

  /// The scroll model's bounds from the view and the page, whose height grows or shrinks as layout proceeds.
  private func syncScrollBounds() {
    guard let geometry, let page = activePage else { return }
    scroll.viewHeight = Double(geometry.viewHeightPx)
    scroll.rowHeight = Double(geometry.cellHeightPx)
    scroll.maxOffset = Double(max(0, page.heightPx - geometry.viewHeightPx))
  }

  private func switchMode(to target: ViewMode) {
    guard target != mode, activePage != nil else { return }
    let place = placeToKeep()
    cancelMotion()
    mode = target
    needsCatchUp = false
    restore(place, on: page(for: target))
    drag.release()
  }

  // MARK: Late content

  private func highlightsReady(on page: Page) {
    if !loggedHighlightError, let error = highlights.loadError {
      loggedHighlightError = true
      ViewerLog.write("syntax highlighting is off: \(error)")
    }
    guard let index = pages.firstIndex(where: { $0 === page }) else {
      // An incoming page has no tiles yet: its colours are applied for its first ones.
      if isIncoming(page) { _ = page.applyPendingHighlights() }
      return
    }
    invalidate(page.applyPendingHighlights(), pageIndex: index)
  }

  private func imagesReady(on page: Page) {
    guard let index = pages.firstIndex(where: { $0 === page }) else {
      if isIncoming(page) { _ = page.takeReadyImageRects() }
      return
    }
    invalidate(page.takeReadyImageRects(), pageIndex: index)
  }

  private func isIncoming(_ page: Page) -> Bool {
    incoming?.pages.contains { $0 === page } ?? false
  }

  private func invalidate(_ rects: [CGRect], pageIndex: Int) {
    let (stale, deleted) = invalidateTiles(covering: rects, pageIndex: pageIndex, cache: &cache, placed: placedTiles)
    staleTiles.formUnion(stale)
    for id in deleted { pending += Kitty.deleteImage(id: id) }
  }

  // MARK: Theme

  private func queryTheme(at t: Double) {
    terminal.write(ThemeWatcher.query)
    themePoll.queried(at: t)
    themeAnswers.queried()
  }

  /// Applies a new theme once its query's answers are in, and asks for the colours again when `themePoll` says.
  private func followTheme(at t: Double) {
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
    var change = latest
    change.theme = newTheme
    change.changedAt = monotonicSeconds()
    submit(change)
  }

  // MARK: File changes

  /// Reads and parses the file off the main thread. A change while that runs reads the file again afterwards.
  private func fileChanged() {
    if unreadChangeAt == nil { unreadChangeAt = monotonicSeconds() }
    guard !isReloading, let changedAt = unreadChangeAt else { return }
    unreadChangeAt = nil
    isReloading = true
    let file = file
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let document = readDocument(at: file)
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.reloaded(document, changedAt: changedAt) }
      }
    }
  }

  /// The file as read after a change that reached the viewer at `changedAt`; nil when it could not be read.
  private func reloaded(_ newDocument: Document?, changedAt: Double) {
    isReloading = false
    if unreadChangeAt != nil { fileChanged() }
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
    submit(PageChange(document: newDocument, theme: latest.theme, endsMissing: true, changedAt: changedAt))
  }

  // MARK: Replacing the pages

  /// What new pages show: the text and theme, whether the text was read after the file was last found missing (so the
  /// swap ends `File not found`), and when the change reached the viewer.
  private struct PageChange {
    var document: Document
    var theme: Theme
    var endsMissing: Bool
    var changedAt: Double
  }

  /// Pages made for a change. They are laid out while the shown pages stay on screen, and replace them once laid out
  /// through the reader's place.
  private struct Incoming {
    var change: PageChange
    var place: SourceAnchor
    var pages: [Page?] = [nil, nil]
    var pacer = LayoutPacer()
  }

  /// Layout of an incoming page per frame: `LayoutScheduler`'s share while the reader waits, 6 ms less one 1.5 ms step,
  /// less whatever layout of the shown page the frame already did.
  private static let incomingLayoutSeconds = LayoutScheduler.urgentSeconds - 0.0015

  /// The latest content: the change held, the one being laid out, or what is shown.
  private var latest: PageChange {
    changes.held ?? incoming?.change
      ?? PageChange(document: document, theme: theme, endsMissing: false, changedAt: monotonicSeconds())
  }

  /// Starts new pages for `change` now, or holds it until the replacement being laid out is shown.
  private func submit(_ change: PageChange) {
    guard let start = changes.submit(change, whileReplacing: incoming != nil) else { return }
    incoming = Incoming(change: start, place: placeToKeep())
  }

  /// The place new pages keep: the place the reader wants, or else the view's. The view's is exact where the shown page
  /// is laid out at the view; otherwise (the view waiting for layout) it is the place incoming pages already keep, or an
  /// estimate, so taking it lays nothing out.
  private func placeToKeep() -> SourceAnchor {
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
  private func stepIncoming(at t: Double, layoutSeconds: Double) {
    guard var next = incoming, let geometry else { return }
    let page = next.pages[mode.pageIndex] ?? makePage(mode, document: next.change.document, theme: next.change.theme)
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
      next.pacer.ran(frameTime: t, endedAt: after, took: after - before, costMultiple: 0.5)
    }
    incoming = next
    guard reachesPlace(isAnimating: scroll.isAnimating) else { return }
    // The reader may have scrolled the shown page meanwhile.
    next.place = placeToKeep()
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
    pages = next.pages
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
    if let held = changes.takeHeld() { submit(held) }
  }

  // MARK: Drawing

  private struct FrameKey: Equatable {
    var geometry: ViewerGeometry
    var slices: [Slice]
    var tiles: [UInt32]
    var bar, progress: UInt32
    var progressWidthPx: Int
    var thumb: UInt32?
    var thumbTopPx: Int
    var notice: String?
  }

  private func draw(at t: Double) {
    guard let geometry, let layout = chromeLayout, let page = activePage else { return }
    _ = scroll.step(to: t)
    // The page at `clampedOffset`, shifted by `overscroll`.
    let offset = Int((scroll.clampedOffset + scroll.overscroll).rounded())
    if let lastDrawnOffset, lastDrawnOffset != offset { scrollbar.noteScroll(at: t) }
    lastDrawnOffset = offset

    let pageIndex = mode.pageIndex
    // A missing file shows no page: `File not found` instead, under the bar.
    let notice = fileMissing ? fileNotFoundNotice(geometry: geometry, color: theme.muted) : nil
    let planned = fileMissing ? [] : planFrame(
      offsetPx: offset, viewHeightPx: geometry.viewHeightPx, pageHeightPx: page.heightPx,
      tileHeightPx: TileRasterizer.tileHeightPx, cellHeightPx: geometry.cellHeightPx, firstRow: geometry.firstPageRow)
    let visible = Set(planned.map { TileKey(page: pageIndex, index: $0.tileIndex) })
    // A slice shows when its tile can be had: made now, or kept from before (stale pixels beat none).
    var slices: [Slice] = [], tileIDs: [UInt32] = []
    needsCatchUp = false
    for slice in planned {
      let key = TileKey(page: pageIndex, index: slice.tileIndex)
      if needsTile(key) {
        if !canDrawTile(index: key.index, laidOutHeightPx: page.laidOutHeightPx, isLayoutComplete: page.isLayoutComplete) {
          needsCatchUp = true
        } else if tileRetry.mayMake(key, at: t) {
          makeTile(key, protecting: visible, at: t)
        }
      } else {
        cache.touch(key, at: t)
      }
      guard let id = cache.imageID(for: key) else { continue }
      slices.append(slice)
      tileIDs.append(id)
    }

    // Chrome.
    let paneWidth = geometry.pane.widthPx
    show(&bar, BarSpec(widthPx: paneWidth, heightPx: layout.barHeightPx, path: shownPath, mode: mode, theme: theme, scale: scale)) {
      ChromeRenderer.bar(layout: layout, widthPx: $0.widthPx, path: $0.path, mode: $0.mode, theme: $0.theme, scale: $0.scale)
    }
    let progressSpec = layout.progressHeightPx > 0
      ? ProgressSpec(widthPx: paneWidth, heightPx: layout.progressHeightPx, theme: theme) : nil
    show(&progress, progressSpec) {
      ChromeRenderer.progressStrip(widthPx: $0.widthPx, heightPx: $0.heightPx, theme: $0.theme)
    }
    let thumbLength = thumbLengthPx(of: page)
    let thumbTop = scrollbar.thumbTopPx(offset: scroll.clampedOffset, maxOffset: scroll.maxOffset, thumbLength: thumbLength)
    let thumbSpec = fileMissing
      ? nil : ThumbSpec(lengthPx: thumbLength, opacityStep: scrollbar.opacityStep(at: t), theme: theme, scale: scale)
    show(&thumb, thumbSpec) {
      ChromeRenderer.thumb(lengthPx: $0.lengthPx, scale: $0.scale, theme: $0.theme, opacityStep: $0.opacityStep)
    }
    guard let barID = bar.imageID else { return }
    let fraction = scroll.maxOffset > 0 ? min(max(scroll.clampedOffset / scroll.maxOffset, 0), 1) : 1
    let progressWidth = progress.imageID == nil ? 0 : Int((fraction * Double(paneWidth)).rounded())

    let key = FrameKey(
      geometry: geometry, slices: slices, tiles: tileIDs, bar: barID, progress: progress.imageID ?? 0,
      progressWidthPx: progressWidth, thumb: thumb.imageID, thumbTopPx: thumbTop, notice: notice)
    let work = tickWork(frameChanged: key != lastFrame, hasPending: !pending.isEmpty, isAnimating: scroll.isAnimating)
    lastTickWasIdle = work == .spareTime
    switch work {
    case .writeFrame:
      if notice != shownNotice {
        // Clears the old notice; the frame places every image again after it.
        pending += "\u{1b}[2J" + (notice ?? "")
        shownNotice = notice
      }
      let (thumbRow, thumbOffsetY) = cellPosition(ofPx: thumbTop, cellPx: geometry.cellHeightPx)
      let ids = Dictionary(zip(slices.map(\.tileIndex), tileIDs), uniquingKeysWith: { first, _ in first })
      let input = FrameInput(
        slices: slices, tileImage: { ids[$0] ?? 0 }, previouslyPlaced: placedTiles, bar: barID,
        progress: progress.imageID ?? 0, progressWidthPx: progressWidth, paneWidthPx: paneWidth, thumb: thumb.imageID,
        thumbRow: thumbRow, thumbOffsetY: thumbOffsetY, thumbX: scrollbar.thumbLeftPx, lastRow: geometry.pane.rows,
        cellWidthPx: geometry.cellWidthPx, cellHeightPx: geometry.cellHeightPx, progressHeightPx: layout.progressHeightPx,
        thumbWidthPx: scrollbar.thumbWidthPx, thumbLengthPx: thumbLength, commands: pending)
      let (output, placed) = encodeFrame(input)
      pending = output
      placedTiles = placed
      lastFrame = key
      if firstPaintMs == nil, !slices.isEmpty, let startTime {
        firstPaintMs = (Date().timeIntervalSince1970 - startTime) * 1000
      }
    case .flushOnly: break
    case .spareTime: prepareNeighbours(page: page, planned: planned, visible: visible, at: t)
    }
  }

  private func thumbLengthPx(of page: Page) -> Int {
    guard let geometry else { return 0 }
    return scrollbar.thumbLengthPx(viewHeight: Double(geometry.viewHeightPx), pageHeight: Double(page.heightPx))
  }

  /// Nothing moved: make the next tile beyond the view in each direction, when it can be drawn without much layout.
  private func prepareNeighbours(page: Page, planned: [Slice], visible: Set<TileKey>, at t: Double) {
    guard let first = planned.first?.tileIndex, let last = planned.last?.tileIndex else { return }
    let count = TileRasterizer.tileCount(pageHeightPx: page.heightPx)
    for index in [last + 1, first - 1] where index >= 0 && index < count {
      let key = TileKey(page: mode.pageIndex, index: index)
      guard needsTile(key), tileRetry.mayMake(key, at: t),
        canDrawTile(index: index, laidOutHeightPx: page.laidOutHeightPx, isLayoutComplete: page.isLayoutComplete)
      else { continue }
      makeTile(key, protecting: visible.union([key]), at: t)
    }
  }

  private func needsTile(_ key: TileKey) -> Bool {
    cache.imageID(for: key) == nil || staleTiles.contains(key)
  }

  /// Draws tile `key` into shared memory and queues its transmission under a new image id.
  private func makeTile(_ key: TileKey, protecting protected: Set<TileKey>, at t: Double) {
    guard let page = pages[key.page], let widthPx = pagesBuiltFor?.widthPx else { return }
    // Nil once the viewer is leaving: nothing more is made.
    guard
      let name = terminal.share(widthPx: widthPx, heightPx: TileRasterizer.tileHeightPx, at: t, fill: { buffer in
        TileRasterizer.draw(page: page, index: key.index, widthPx: widthPx, into: buffer)
      })
    else { return }
    let id = newImageID()
    pending += Kitty.transmitShared(id: id, width: widthPx, height: TileRasterizer.tileHeightPx, shmName: name)
    staleTiles.remove(key)
    for old in cache.insert(key, imageID: id, protected: protected, at: t) {
      pending += Kitty.deleteImage(id: old)
      placedTiles.remove(old)
    }
  }

  /// Uploads `spec`'s image into `slot` when it changed, deleting the image it replaces.
  private func show<Spec: Equatable>(_ slot: inout ChromeSlot<Spec>, _ spec: Spec?, render: (Spec) -> CGImage) {
    let (upload, delete) = slot.show(spec) { newImageID() }
    if let delete { pending += Kitty.deleteImage(id: delete) }
    guard let upload, let spec else { return }
    let image = render(spec)
    let bytes = ChromeRenderer.straightRGBA(image)
    guard
      let name = terminal.share(widthPx: image.width, heightPx: image.height, at: monotonicSeconds(), fill: { buffer in
        bytes.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
      })
    else { return }
    pending += Kitty.transmitShared(id: upload, width: image.width, height: image.height, shmName: name)
  }

  private func newImageID() -> UInt32 {
    defer { nextImageID &+= 1 }
    return nextImageID
  }

  // MARK: Input

  private var isShowingPage: Bool { geometry != nil && !tooSmall && activePage != nil && !fileMissing }

  private func handle(_ event: InputEvent) {
    switch event {
    case .key(let key): handle(key)
    case .mouse(let mouse): handle(mouse)
    case .graphicsReply(let id, let ok, let message): handleReply(id: id, ok: ok, message: message)
    case .color(let slot, let color):
      themeAnswers.received(slot, at: monotonicSeconds())
      themePoll.answered()
      if let newTheme = themeWatcher.receive(slot, color) { pendingTheme = newTheme }
    // Asked by the next frame, a second after the last query at the soonest.
    case .appearanceChanged: themePoll.request()
    }
  }

  private func handle(_ key: Key) {
    let rowHeight = Double(geometry?.cellHeightPx ?? 0), viewHeight = Double(geometry?.viewHeightPx ?? 0)
    guard let action = keyAction(key, rowHeightPx: rowHeight, viewHeightPx: viewHeight) else { return }
    if action == .quit { terminal.leaveAndExit() }
    guard isShowingPage else { return }
    switch action {
    case .scroll(let px):
      cancelMotion()
      scroll.scroll(byPx: px)
    case .jumpToTop:
      cancelMotion()
      scroll.jump(to: 0, animated: true)
    case .jumpToEnd:
      cancelMotion()
      // The end is an estimate until the page is laid out whole: the scheduler keeps heading for it.
      scheduler.follower.start(at: monotonicSeconds())
    case .toggleMode: switchMode(to: mode == .preview ? .raw : .preview)
    case .quit: break
    }
  }

  private func handle(_ mouse: MouseEvent) {
    guard isShowingPage, let page = activePage else { return }
    let t = monotonicSeconds()
    switch mouse.kind {
    case .wheelUp, .wheelDown:
      cancelMotion()
      scroll.wheelTick(direction: mouse.kind == .wheelUp ? -1 : 1, at: t)
    case .press:
      if let target = chromeLayout?.mode(atX: mouse.xPx, y: mouse.yPx) {
        switchMode(to: target)
        return
      }
      let length = thumbLengthPx(of: page)
      let top = scrollbar.thumbTopPx(offset: scroll.clampedOffset, maxOffset: scroll.maxOffset, thumbLength: length)
      switch drag.press(
        x: mouse.xPx, y: mouse.yPx, scrollbar: scrollbar, thumbTop: top, thumbLength: length, maxOffset: scroll.maxOffset)
      {
      case .jumped(let offset):
        cancelMotion()
        scroll.jump(to: offset, animated: false)
        scrollbar.noteScroll(at: t)
      case .grabbedThumb:
        cancelMotion()
        scrollbar.noteScroll(at: t)
      case .missed: break
      }
    case .move:
      if let offset = drag.offset(
        pointerY: mouse.yPx, scrollbar: scrollbar, thumbLength: thumbLengthPx(of: page), maxOffset: scroll.maxOffset)
      {
        cancelMotion()
        scroll.jump(to: offset, animated: false)
        scrollbar.noteScroll(at: t)
      } else {
        scrollbar.pointerMoved(x: mouse.xPx, y: mouse.yPx, at: t)
      }
    case .release: drag.release()
    }
  }

  private func handleReply(id: UInt32, ok: Bool, message: String) {
    let chromeIDs = Set([bar.imageID, progress.imageID, thumb.imageID].compactMap { $0 })
    switch routeReply(id: id, ok: ok, message: message, cache: &cache, chromeImageIDs: chromeIDs) {
    case .none: return
    case .error(let line): ViewerLog.write(line)
    case .tileGone(let key):
      placedTiles.remove(id)
      if tileRetry.failed(key, at: monotonicSeconds()) {
        ViewerLog.write("tile \(key.index) of page \(key.page) keeps being lost (\(message)); retrying it every 2 s")
      }
      lastFrame = nil
    case .chromeGone:
      _ = bar.forget(imageID: id) || progress.forget(imageID: id) || thumb.forget(imageID: id)
      lastFrame = nil
    case .unknownGone: lastFrame = nil
    }
  }

  private func receive(_ event: NativeScrollEvent) {
    nativeEventCount += 1
    let before = scroll.offset
    scroll.nativeScroll(deltaPx: event.deltaPx, phase: event.phase, momentum: event.momentum, at: monotonicSeconds())
    // A gesture that moved this page is scroll input.
    if scroll.offset != before { cancelMotion() }
  }

  // MARK: Debug state

  private func writeDebugState(at t: Double) {
    guard debugWriter != nil else { return }
    let state = DebugState(
      mode: mode == .preview ? "preview" : "raw", offset: scroll.offset, pageHeightPx: activePage?.heightPx ?? 0,
      widthPx: geometry?.pane.widthPx ?? 0, tiles: cache.count, nativeEvents: nativeEventCount, tooSmall: tooSmall,
      firstPaintMs: firstPaintMs, layoutComplete: activePage?.isLayoutComplete ?? false,
      followingEnd: scheduler.follower.isFollowing, longestFrameGapMs: (longestFrameGap * 1000).rounded(),
      lastEndFollowMs: scheduler.follower.lastDuration.map { ($0 * 1000).rounded() }, fileMissing: fileMissing,
      background: String(format: "#%02x%02x%02x", theme.background.r, theme.background.g, theme.background.b),
      replacing: incoming != nil, lastSwapMs: lastSwapMs)
    debugWriter?.update(state, at: t)
  }
}

extension ViewMode {
  /// The page's index in the viewer's pages and in `TileKey.page`.
  var pageIndex: Int {
    switch self {
    case .preview: 0
    case .raw: 1
    }
  }
}
