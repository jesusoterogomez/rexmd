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
/// the pane size, steps the scroll model, makes any missing visible tile and writes one synchronized update, or
/// nothing when nothing changed; idle frames prepare the next tile each way and lay out more of the page.
@MainActor public final class Viewer {
  private let file: URL
  private let shownPath: String
  private var debugWriter: DebugStateWriter?
  private let terminal = TerminalSession()
  private var parser = InputParser()
  private var gate = StartupGate()
  private let theme = Theme.fallbackDark
  private let highlights = HighlightStore()
  private let images: FileImageProvider
  private var document = Document(blocks: [], source: "", lineCount: 0)
  private var startTime: Double?

  // Geometry: nil until the gate opens.
  private var geometry: ViewerGeometry?
  private var scale = DisplayScale.fallback
  private var lastScaleCheck = -Double.infinity
  private var tooSmall = false

  // Pages, by `ViewMode.pageIndex`; built when first shown, for `pagesBuiltFor`.
  private var pages: [Page?] = [nil, nil]
  private var pagesBuiltFor: (widthPx: Int, scale: Double)?
  private var mode = ViewMode.preview
  private var scroll = ScrollModel()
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
  private var bar = ChromeSlot<BarSpec>()
  private var progress = ChromeSlot<ProgressSpec>()
  private var thumb = ChromeSlot<ThumbSpec>()
  private var nextImageID: UInt32 = 1
  private var sharedMemory = SharedMemoryLedger()
  /// Commands for the terminal not written yet: transmissions and deletes.
  private var pending = ""
  /// What the last frame placed; nil forces the next frame to place everything again.
  private var lastFrame: FrameKey?
  private var lastDrawnOffset: Int?
  /// When the last frame was written.
  private var lastFrameAt = -Double.infinity

  // Input and diagnostics.
  private var monitor: NativeScrollMonitor?
  private var sources: [any DispatchSourceProtocol] = []
  private var nativeEventCount = 0
  private var firstPaintMs: Double?
  private var loggedHighlightError = false

  static let tileBudgetBytes = 64_000_000
  static let layoutBudget = Duration.microseconds(1_500)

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
    terminal.enter()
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
    shutdown()
  }

  // MARK: Run loop

  private func startSources() {
    let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
    input.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readInput() } }
    input.resume()
    let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
    timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
    timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
    timer.resume()
    sources = [input, timer]
    for signalNumber in [SIGINT, SIGTERM, SIGHUP] {
      signal(signalNumber, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
      source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.shutdown() } }
      source.resume()
      sources.append(source)
    }
  }

  /// Leaves the terminal as it was, unlinks shared memory the terminal has not read, and exits.
  private func shutdown() -> Never {
    monitor?.stop()
    terminal.leave()
    for name in sharedMemory.takeAll() { unlinkSharedTile(name) }
    exit(0)
  }

  private func readInput() {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    let count = read(STDIN_FILENO, &buffer, buffer.count)
    if count < 0, errno == EINTR || errno == EAGAIN { return }
    guard count > 0 else { shutdown() }
    for event in parser.feed(Array(buffer[0..<count])) { handle(event) }
    tick()
  }

  /// One frame.
  private func tick() {
    let t = monotonicSeconds()
    if geometry == nil {
      let size = PaneSize.read(fd: STDOUT_FILENO)
      guard let opened = gate.observe(size, at: t) else {
        // A real size that has not settled yet: build the page for it now, so it is ready if the gate opens on it.
        if let size, !size.isRexDefault, !ViewerGeometry(pane: size).isTooSmall { prepare(for: size, at: t) }
        writeDebugState(at: t)
        return
      }
      if lastScaleCheck == -.infinity {
        scale = DisplayScale.current()
        lastScaleCheck = t
      }
      apply(opened)
    } else {
      var scaleChanged = false
      // `DisplayScale.current()` takes about 0.7 ms, so it waits for a pause in drawing.
      if t - lastScaleCheck >= 1, t - lastFrameAt >= 0.1 {
        lastScaleCheck = t
        let current = DisplayScale.current()
        scaleChanged = current != scale
        scale = current
      }
      // A changed scale is handled exactly like a changed pane size.
      if let size = PaneSize.read(fd: STDOUT_FILENO), scaleChanged || size != geometry?.pane {
        apply(size)
      }
    }
    if !tooSmall { draw(at: t) }
    flush()
    writeDebugState(at: t)
  }

  private func flush() {
    terminal.write(pending)
    pending = ""
  }

  /// Builds the page for `size` before the gate opens. Nothing is drawn.
  private func prepare(for size: PaneSize, at t: Double) {
    if lastScaleCheck == -.infinity {
      scale = DisplayScale.current()
      lastScaleCheck = t
    }
    if pagesBuiltFor.map({ $0.widthPx != size.widthPx || $0.scale != scale }) ?? true {
      rebuildPages(widthPx: size.widthPx)
    }
  }

  // MARK: Size and pages

  /// Lays the viewer out for `size` and the current scale. A new width or scale rebuilds the pages, keeping the place.
  private func apply(_ size: PaneSize) {
    let newGeometry = ViewerGeometry(pane: size)
    let wasTooSmall = tooSmall
    geometry = newGeometry
    tooSmall = newGeometry.isTooSmall
    if tooSmall {
      // Every placement goes; images stay for when the pane grows again.
      pending += tooSmallScreen(columns: size.columns)
      placedTiles = []
      lastFrame = nil
      drag.release()
      return
    }
    if wasTooSmall {
      pending += "\u{1b}[2J"
      lastFrame = nil
    }
    if scrollbarScale != scale {
      scrollbar = ScrollbarModel(scale: scale)
      scrollbarScale = scale
    }
    chromeLayout = ChromeLayout(paneWidthPx: size.widthPx, cellHeightPx: newGeometry.cellHeightPx, scale: scale)
    scrollbar.paneWidthPx = size.widthPx
    scrollbar.trackTopPx = newGeometry.cellHeightPx
    scrollbar.trackHeightPx = newGeometry.viewHeightPx
    if pagesBuiltFor.map({ $0.widthPx != size.widthPx || $0.scale != scale }) ?? true {
      rebuildPages(widthPx: size.widthPx)
    }
    syncScrollBounds()
  }

  /// Makes the pages again for `widthPx` and the current scale, deleting every tile, and keeps the reader's place.
  private func rebuildPages(widthPx: Int) {
    let anchor = activePage.map { SourceAnchor.capture(in: $0, atY: scroll.clampedOffset) }
    for id in cache.removeAll() { pending += Kitty.deleteImage(id: id) }
    placedTiles = []
    staleTiles = []
    lastFrame = nil
    pages = [nil, nil]
    pagesBuiltFor = (widthPx, scale)
    cache = TileCache(
      budgetBytes: Self.tileBudgetBytes, tileBytes: widthPx * TileRasterizer.tileHeightPx * 4)
    let page = page(for: mode)
    guard let anchor else { return }
    let y = anchor.y(in: page)
    syncScrollBounds()
    scroll.jump(to: y, animated: false)
  }

  private var activePage: Page? { pages[mode.pageIndex] }

  /// The page for `mode`, built now when it is not yet.
  private func page(for mode: ViewMode) -> Page {
    if let page = pages[mode.pageIndex] { return page }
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
    pages[mode.pageIndex] = page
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
    guard target != mode, let from = activePage else { return }
    let anchor = SourceAnchor.capture(in: from, atY: scroll.clampedOffset)
    mode = target
    let y = anchor.y(in: page(for: target))
    syncScrollBounds()
    scroll.jump(to: y, animated: false)
    drag.release()
  }

  // MARK: Late content

  private func highlightsReady(on page: Page) {
    if !loggedHighlightError, let error = highlights.loadError {
      loggedHighlightError = true
      ViewerLog.write("syntax highlighting is off: \(error)")
    }
    guard let index = pages.firstIndex(where: { $0 === page }) else { return }
    invalidate(page.applyPendingHighlights(), pageIndex: index)
  }

  private func imagesReady(on page: Page) {
    guard let index = pages.firstIndex(where: { $0 === page }) else { return }
    invalidate(page.takeReadyImageRects(), pageIndex: index)
  }

  /// Tiles covering `rects` have new pixels. One on screen is made again when next placed; any other is dropped.
  private func invalidate(_ rects: [CGRect], pageIndex: Int) {
    for rect in rects {
      for index in TileRasterizer.tileIndexes(intersecting: rect) {
        let key = TileKey(page: pageIndex, index: index)
        guard let id = cache.imageID(for: key) else { continue }
        if placedTiles.contains(id) {
          staleTiles.insert(key)
        } else {
          _ = cache.forget(imageID: id)
          pending += Kitty.deleteImage(id: id)
        }
      }
    }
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
  }

  private func draw(at t: Double) {
    guard let geometry, let layout = chromeLayout, let page = activePage else { return }
    syncScrollBounds()
    _ = scroll.step(to: t)
    // The page at `clampedOffset`, shifted by `overscroll`.
    let offset = Int((scroll.clampedOffset + scroll.overscroll).rounded())
    if let lastDrawnOffset, lastDrawnOffset != offset { scrollbar.noteScroll(at: t) }
    lastDrawnOffset = offset

    let pageIndex = mode.pageIndex
    let slices = planFrame(
      offsetPx: offset, viewHeightPx: geometry.viewHeightPx, pageHeightPx: page.heightPx,
      tileHeightPx: TileRasterizer.tileHeightPx, cellHeightPx: geometry.cellHeightPx, firstRow: geometry.firstPageRow)
    let visible = Set(slices.map { TileKey(page: pageIndex, index: $0.tileIndex) })
    for slice in slices {
      let key = TileKey(page: pageIndex, index: slice.tileIndex)
      if needsTile(key) { makeTile(key, protecting: visible, at: t) } else { cache.touch(key, at: t) }
    }
    let tileIDs = slices.map { cache.imageID(for: TileKey(page: pageIndex, index: $0.tileIndex)) ?? 0 }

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
    let thumbSpec = ThumbSpec(lengthPx: thumbLength, opacityStep: scrollbar.opacityStep(at: t), theme: theme, scale: scale)
    show(&thumb, thumbSpec) {
      ChromeRenderer.thumb(lengthPx: $0.lengthPx, scale: $0.scale, theme: $0.theme, opacityStep: $0.opacityStep)
    }
    guard let barID = bar.imageID else { return }
    let fraction = scroll.maxOffset > 0 ? min(max(scroll.clampedOffset / scroll.maxOffset, 0), 1) : 1
    let progressWidth = progress.imageID == nil ? 0 : Int((fraction * Double(paneWidth)).rounded())

    let key = FrameKey(
      geometry: geometry, slices: slices, tiles: tileIDs, bar: barID, progress: progress.imageID ?? 0,
      progressWidthPx: progressWidth, thumb: thumb.imageID, thumbTopPx: thumbTop)
    if key != lastFrame {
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
      lastFrameAt = t
      if firstPaintMs == nil, !slices.isEmpty, let startTime {
        firstPaintMs = (Date().timeIntervalSince1970 - startTime) * 1000
      }
    } else if pending.isEmpty, !scroll.isAnimating {
      useSpareTime(page: page, slices: slices, visible: visible, at: t)
    }
  }

  private func thumbLengthPx(of page: Page) -> Int {
    guard let geometry else { return 0 }
    return scrollbar.thumbLengthPx(viewHeight: Double(geometry.viewHeightPx), pageHeight: Double(page.heightPx))
  }

  /// Nothing moved: make the next tile beyond the view in each direction, or else lay out more of the pages.
  private func useSpareTime(page: Page, slices: [Slice], visible: Set<TileKey>, at t: Double) {
    if let first = slices.first?.tileIndex, let last = slices.last?.tileIndex {
      let count = TileRasterizer.tileCount(pageHeightPx: page.heightPx)
      var made = false
      for index in [last + 1, first - 1] where index >= 0 && index < count {
        let key = TileKey(page: mode.pageIndex, index: index)
        guard needsTile(key) else { continue }
        makeTile(key, protecting: visible.union([key]), at: t)
        made = true
      }
      if made { return }
    }
    if !page.isLayoutComplete {
      page.continueLayout(budget: Self.layoutBudget)
    } else if let other = pages[1 - mode.pageIndex], !other.isLayoutComplete {
      other.continueLayout(budget: Self.layoutBudget)
    }
  }

  private func needsTile(_ key: TileKey) -> Bool {
    cache.imageID(for: key) == nil || staleTiles.contains(key)
  }

  /// Draws tile `key` into shared memory and queues its transmission under a new image id.
  private func makeTile(_ key: TileKey, protecting protected: Set<TileKey>, at t: Double) {
    guard let page = pages[key.page], let widthPx = pagesBuiltFor?.widthPx else { return }
    let id = newImageID()
    let name = makeSharedTile(widthPx: widthPx, heightPx: TileRasterizer.tileHeightPx) { buffer in
      TileRasterizer.draw(page: page, index: key.index, widthPx: widthPx, into: buffer)
    }
    recordShared(name, at: t)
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
    let name = makeSharedTile(widthPx: image.width, heightPx: image.height) { buffer in
      bytes.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    }
    recordShared(name, at: monotonicSeconds())
    pending += Kitty.transmitShared(id: upload, width: image.width, height: image.height, shmName: name)
  }

  private func newImageID() -> UInt32 {
    defer { nextImageID &+= 1 }
    return nextImageID
  }

  private func recordShared(_ name: String, at t: Double) {
    for expired in sharedMemory.record(name, at: t) { unlinkSharedTile(expired) }
  }

  // MARK: Input

  private var isShowingPage: Bool { geometry != nil && !tooSmall && activePage != nil }

  private func handle(_ event: InputEvent) {
    switch event {
    case .key(let key): handle(key)
    case .mouse(let mouse): handle(mouse)
    case .graphicsReply(let id, let ok, let message): handleReply(id: id, ok: ok, message: message)
    case .color, .appearanceChanged: break
    }
  }

  private func handle(_ key: Key) {
    let rowHeight = Double(geometry?.cellHeightPx ?? 0), viewHeight = Double(geometry?.viewHeightPx ?? 0)
    guard let action = keyAction(key, rowHeightPx: rowHeight, viewHeightPx: viewHeight) else { return }
    if action == .quit { shutdown() }
    guard isShowingPage else { return }
    switch action {
    case .scroll(let px): scroll.scroll(byPx: px)
    case .jumpToTop: scroll.jump(to: 0, animated: true)
    case .jumpToEnd:
      // The end is an estimate until the page is laid out whole.
      activePage?.ensureLayout(throughY: .infinity)
      syncScrollBounds()
      scroll.jump(to: scroll.maxOffset, animated: true)
    case .toggleMode: switchMode(to: mode == .preview ? .raw : .preview)
    case .quit: break
    }
  }

  private func handle(_ mouse: MouseEvent) {
    guard isShowingPage, let page = activePage else { return }
    let t = monotonicSeconds()
    switch mouse.kind {
    case .wheelUp: scroll.wheelTick(direction: -1, at: t)
    case .wheelDown: scroll.wheelTick(direction: 1, at: t)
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
        scroll.jump(to: offset, animated: false)
        scrollbar.noteScroll(at: t)
      case .grabbedThumb: scrollbar.noteScroll(at: t)
      case .missed: break
      }
    case .move:
      if let offset = drag.offset(
        pointerY: mouse.yPx, scrollbar: scrollbar, thumbLength: thumbLengthPx(of: page), maxOffset: scroll.maxOffset)
      {
        scroll.jump(to: offset, animated: false)
        scrollbar.noteScroll(at: t)
      } else {
        scrollbar.pointerMoved(x: mouse.xPx, y: mouse.yPx, at: t)
      }
    case .release: drag.release()
    }
  }

  /// An `ENOENT` reply means the terminal dropped an image: forget it so it is made again, and repaint. Other errors
  /// are logged.
  private func handleReply(id: UInt32, ok: Bool, message: String) {
    guard !ok else { return }
    guard message.hasPrefix("ENOENT") else {
      ViewerLog.write("graphics reply for image \(id): \(message)")
      return
    }
    if cache.forget(imageID: id) != nil {
      placedTiles.remove(id)
    } else if !bar.forget(imageID: id), !progress.forget(imageID: id) {
      _ = thumb.forget(imageID: id)
    }
    lastFrame = nil
  }

  private func receive(_ event: NativeScrollEvent) {
    nativeEventCount += 1
    scroll.nativeScroll(deltaPx: event.deltaPx, phase: event.phase, momentum: event.momentum, at: monotonicSeconds())
  }

  // MARK: Debug state

  private func writeDebugState(at t: Double) {
    guard debugWriter != nil else { return }
    let state = DebugState(
      mode: mode == .preview ? "preview" : "raw", offset: scroll.offset, pageHeightPx: activePage?.heightPx ?? 0,
      widthPx: geometry?.pane.widthPx ?? 0, tiles: cache.count, nativeEvents: nativeEventCount, tooSmall: tooSmall,
      firstPaintMs: firstPaintMs)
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
