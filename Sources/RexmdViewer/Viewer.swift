import AppKit
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal

/// `rexmd view FILE`: shows a Markdown file in the terminal pane it runs in, drawn with the kitty graphics protocol.
///
/// The bar (path, `raw | preview` toggle, progress strip) runs across the top, `ChromeLayout.barHeightPx` tall; the
/// page shows below it as tiles, from the bar's bottom (`ViewerGeometry.viewTopPx`), with an overlay scrollbar. Nothing is painted until the pane has its real size (`StartupGate`). On every display refresh
/// while anything moves, works or was just touched (less often otherwise: Viewer+Loop.swift) a frame reads
/// the pane size, does any layout step due (`LayoutScheduler`), steps the scroll model, makes any missing visible tile
/// (a frame that scrolls the view makes them only within `tileStartSeconds`, leaving the rest to the next frames) and
/// writes one synchronized update, or nothing when nothing changed; idle frames prepare the next tile each way. Writes
/// go out on a writer queue (`TerminalSession.write`), and while the terminal has not taken the last one no frame is
/// drawn.
/// No frame lays out much of the page synchronously: tiles far below the laid-out part wait for budgeted layout, and a
/// mode switch or a new width lays out for at most `syncPlaceSeconds` (16 ms) at once, then lets budgeted layout reach
/// the reader's place (`readerPlace`).
///
/// The page follows the terminal's colours (`ThemeWatcher`) and the file on disk (`FileWatcher`). A new theme or a
/// changed file makes new pages, laid out a step at a time while the current ones stay on screen, and swapped in, with
/// the reader's place kept, in one synchronized update once laid out through that place.
@MainActor public final class Viewer {
  /// The file shown.
  let file: URL
  /// The file's path as the bar shows it: home-relative, invisible characters escaped.
  let shownPath: String
  private var debugWriter: DebugStateWriter?
  let terminal = TerminalSession()
  private var parser = InputParser()
  private var inputBuffer = [UInt8](repeating: 0, count: 65_536)
  private var gate = StartupGate()
  var theme = Theme.fallbackDark
  private let highlights = HighlightStore()
  /// Mermaid diagrams; its web view is made only when a page shows a diagram.
  let diagrams = DiagramStore()
  let images: FileImageProvider
  var document = Document(blocks: [], source: "", lineCount: 0)
  private var startTime: Double?

  // Geometry: nil until the gate opens.
  var geometry: ViewerGeometry?
  private(set) var scale = DisplayScale.fallback
  private var lastScaleCheck = -Double.infinity
  private var isMeasuringScale = false
  /// A scale check finished off the main thread, for the next frame: `.some(nil)` when it found no Rex window.
  private var finishedScaleCheck: DisplayReading??
  private var tooSmall = false

  // Pages, by `ViewMode.pageIndex`; built when first shown, for `pagesBuiltFor`.
  var pages: [Page?] = [nil, nil]
  private var pagesBuiltFor: PageBuild?
  var mode = ViewMode.preview
  var scroll = ScrollModel()
  private var scheduler = LayoutScheduler(clock: monotonicSeconds)
  var scrollbar = ScrollbarModel(scale: DisplayScale.fallback)
  private var scrollbarScale = DisplayScale.fallback
  private var chromeLayout: ChromeLayout?
  var currentChromeLayout: ChromeLayout? { chromeLayout }
  private var drag = ScrollbarDrag()
  /// Selecting text and copying it (Viewer+Selection.swift).
  var selecting = SelectionTracker()
  /// Makes tiles, redrawing only their changed rows when it can (TilePainter.swift).
  let tilePainter = TilePainter()
  /// The reader's zoom of the page content, for the pane's lifetime (Viewer+Replacement.swift `changeZoom`).
  var zoom = 1.0
  /// The pointer over the bar: what it hovers (Viewer+Bar.swift).
  var barPointer = BarPointer()
  /// Scrolling wide code blocks sideways (Viewer+CodeScroll.swift).
  var codeScroll = CodeScrollTracker()
  /// Following links and hovering them (Viewer+Links.swift).
  var links = LinkState()
  /// Finding text on the page (Viewer+Find.swift).
  var find = FindState()
  /// The copy button on a hovered code block (Viewer+CodeCopy.swift).
  var codeCopy = CodeCopyHover()
  /// The full-pane diagram viewer while it is open, and a press on a diagram waiting to become a click that opens it
  /// (Viewer+DiagramViewer.swift).
  var diagramViewer: DiagramViewerState?
  var diagramPress: DiagramPress?
  /// A wide code block or diagram sliding sideways as a picture of its own (Viewer+BlockSlide.swift), a mouse drag
  /// moving a diagram (Viewer+DiagramGrab.swift), and the motion of the block moved sideways last: its stretch past an
  /// end, spring back, bounce, wheel ease or coast (Viewer+CodeScroll.swift).
  var blockSlide: BlockSlideState?
  var blockSlideJobs = 0
  var diagramGrab: DiagramGrab?
  var sideways: SidewaysMotionState?
  /// Input logged for diagnosis when `REXMD_INPUT_TRACE=1` (InputTrace.swift).
  let inputTrace = InputTrace.fromEnvironment()
  /// Rex's sidebar swipe, paused while the pointer is over a diagram, a code block that scrolls sideways or the diagram
  /// viewer, and the pointer as it sees it (SwipeGuard.swift).
  let swipeGuard = SwipeGuard.fromEnvironment()
  var swipePointer = SwipeGuardPointer()
  var rexIsFrontmost = true
  /// When the bar's key block note was asked for, once a version, when Rex's key block needs `rexmd setup`
  /// (Viewer+KeyBlock.swift).
  var keyBlockNoteAt: Double?

  // What the terminal holds.
  private var cache = TileCache(budgetBytes: Viewer.tileBudgetBytes, tileBytes: 1)
  /// Tile images placed by the last frame.
  private var placedTiles: Set<UInt32> = []
  /// Cached tiles on screen whose pixels changed (highlighting, images): made again under a new id when next placed.
  private var staleTiles: Set<TileKey> = []
  private var tileRetry = TileRetry()
  private var chromeRetry = LossRetry<ChromePart>()
  private var bar = ChromeSlot<BarSpec>()
  private var progress = ChromeSlot<ProgressSpec>()
  private var thumb = ChromeSlot<ThumbSpec>()
  /// The page-background strip shown above the page while overscroll pulls it down; made when first needed.
  private var backdrop = ChromeSlot<BackdropSpec>()
  /// The link footer at the page area's bottom while a link is hovered, and the size of the image it holds.
  private var footer = ChromeSlot<FooterSpec>()
  private var footerSize: (widthPx: Int, heightPx: Int)?
  /// The find panel at the page area's top right while find is open.
  private var findPanel = ChromeSlot<FindPanelSpec>()
  /// The copy button in the corner of the hovered code block, and the size of the image it holds.
  private var codeCopyButton = ChromeSlot<CodeCopySpec>()
  private var codeCopySize: (widthPx: Int, heightPx: Int)?
  /// The diagram viewer's zoom pill and close button while it is open.
  private var diagramControls = ChromeSlot<DiagramControlsSpec>()
  private var diagramClose = ChromeSlot<DiagramCloseSpec>()
  /// A sliding block's sideways indicator.
  private var blockSlideThumbSlot = ChromeSlot<SlideThumbSpec>()
  private var nextImageID: UInt32 = 1
  /// Commands for the terminal not written yet: transmissions and deletes.
  private var pending = ""
  /// What the last frame placed; nil forces the next frame to place everything again.
  private var lastFrame: FrameKey?
  var lastDrawnOffset: Int?
  /// When the last tick started.
  private(set) var lastTickAt = -Double.infinity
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
  var readerPlace = ReaderPlace()

  // Theme and file following (Viewer+Replacement.swift).
  private var themeWatcher = ThemeWatcher()
  var themePoll = ThemePoll()
  /// When the first colour query was sent: the first paint waits from then.
  private var themeFirstQueriedAt = -Double.infinity
  /// A new theme from the terminal, waiting for the rest of its query's answers.
  var pendingTheme: Theme?
  var fileWatcher: FileWatcher?
  var isReloading = false
  /// A change reached the viewer while the file was being read: it is read again once that read is done.
  var hasUnreadChange = false
  /// Changes waiting for the replacement being laid out to be shown.
  var changes = ReplacementQueue<PageChange>()
  /// The file is gone: the page area shows `File not found`.
  var fileMissing = false
  /// The `File not found` text on screen, nil for none.
  private var shownNotice: String?
  /// Pages for a new theme or file, being laid out until they can replace the shown ones.
  var incoming: Incoming?

  // Input and diagnostics.
  var monitor: NativeScrollMonitor?
  private var sources: [any DispatchSourceProtocol] = []
  /// The frame timer and its rate (Viewer+Loop.swift).
  var loop = FrameLoop()
  /// Since when, before the gate opens, the pane has had no size of its own; whether this frame wrote a frame or made a
  /// tile in spare time, so the next frame looks again.
  private var paneSizeMissingSince: Double?
  private var frameWasWritten = false
  private var preparedTile = false
  private var firstPaintMs: Double?
  /// When the size the gate opened on was first seen, on the monotonic clock.
  private var realSizeSeenAt: Double?
  private var firstPaintAfterSizeMs: Double?
  /// When the first paint started waiting for diagrams read from the disk cache (`waitsForCachedDiagrams`).
  private var cachedDiagramWaitStart: Double?
  /// When the first frame showing drawn diagrams, none still waiting, was painted, in ms from the process starting.
  private var diagramsShownMs: Double?
  private var longestFrameGap = 0.0
  /// Frame-path work of frames that moved the view; whether this frame counts, and whether it wrote a moved view.
  private var frameWork = FrameWorkStats()
  private var frameIsMeasured = false
  private var frameMovedView = false
  /// For `--debug-state`: the pane size last read, and what the first paint waits for until it is done.
  private var lastPaneRead: PaneSize?
  private var waitingFor: String? = "a pane size"
  private var loggedHighlightError = false

  static let tileBudgetBytes = 64_000_000
  /// How long a frame that scrolls the view may have spent drawing for it to start another tile, so frame-path work
  /// stays under 2 ms per frame.
  static let tileStartSeconds = 0.002

  public init(file: URL, debugStatePath: String?) {
    self.file = file.standardizedFileURL
    // A name with a bidi override or a line break shows them escaped, as the link footer does.
    shownPath = visibleText(homeRelativePath(self.file.path, home: NSHomeDirectory()))
    debugWriter = debugStatePath.map { DebugStateWriter(path: $0) }
    images = FileImageProvider(baseDirectory: self.file.deletingLastPathComponent())
  }

  /// Runs until Ctrl-C, SIGINT, SIGTERM, SIGHUP or the end of input, then restores the terminal and exits. A file
  /// that cannot be read at start (deleted, or no permission) shows `File not found` until it can be, as one that
  /// goes away later does.
  public func run() -> Never {
    startTime = processStartTime()
    // A process started from a shell runs its main thread at the default class, which the scheduler may put on
    // efficiency cores or behind other work while frames are drawn; every frame runs on this thread.
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
    // Watched from before the read, so no change after it is missed; one just before it only reads the file again.
    fileWatcher = FileWatcher(url: file) { [weak self] in self?.fileChanged() }
    let data: Data?
    do {
      data = try Data(contentsOf: file)
    } catch {
      ViewerLog.write("cannot read \(file.path): \(error.localizedDescription)")
      data = nil
      fileMissing = true
    }
    launchScale.start()
    terminal.enter()
    // Asked before parsing, so the colours are usually in before the gate opens.
    themeFirstQueriedAt = monotonicSeconds()
    queryTheme(at: themeFirstQueriedAt)
    startSignalSources()
    // Ahead of the guard's first switch, which then finds Rex's actions as the refresh left them.
    startKeyBlockRefresh()
    startSwipeGuard()
    // The gate's wait starts now: the file is parsed, and the page built, while it waits for a stable size.
    _ = gate.observe(PaneSize.read(fd: STDOUT_FILENO), at: monotonicSeconds())
    if let data { document = parseMarkdown(data) }
    // Diagrams never drawn before have their web view made right after the first paint, which making it would delay;
    // diagrams on disk are read meanwhile.
    diagrams.holdsRenderer = true
    diagrams.prepare(sources: MermaidDiagram.sources(in: document.blocks))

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
      // `@Sendable`: written in a main-actor method, the closure would otherwise be main-actor code, which the runtime
      // checks (and warns about, on the terminal) when the signal queue runs it.
      source.setEventHandler { @Sendable in terminal.leaveAndExit() }
      source.resume()
      sources.append(source)
    }
  }

  private func startSources() {
    let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
    input.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readInput() } }
    input.resume()
    sources.append(input)
    startFrameLoop()
  }

  private func readInput() {
    let count = inputBuffer.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
    if count < 0, errno == EINTR || errno == EAGAIN { return }
    guard count > 0 else { terminal.leaveAndExit() }
    let events = parser.feed(Array(inputBuffer[0..<count]), at: monotonicSeconds())
    inputTrace?.record(inputBuffer[0..<count], events: events)
    for event in events { handle(event) }
    // Colour answers that change nothing and graphics `OK`s need no frame.
    if events.contains(where: isReaderInput) { noteInput(at: monotonicSeconds()) }
    if events.contains(where: wantsFrame) || pendingTheme != nil { frameNow() }
  }

  /// One frame, for the time of the display refresh that ran it (`refreshedAt`, from `displayRefreshed`) or for now
  /// (`FramePacing.frameTime`).
  func tick(refreshedAt: Double? = nil) {
    let t = FramePacing.frameTime(refreshedAt: refreshedAt, now: monotonicSeconds(), lastFrameAt: lastTickAt)
    // A gap counts only after a frame that left the loop at full rate: a resting loop is not a stall.
    if lastTickWasPainted, loop.rate == .frames { longestFrameGap = max(longestFrameGap, t - lastTickAt) }
    beginFrame()
    frameWasWritten = false
    preparedTile = false
    defer {
      let settled = geometry != nil && t - (realSizeSeenAt ?? t) >= LoopRate.startupPatienceSeconds
      endFrame(
        at: t, workLeft: frameWorkLeft, isPainted: firstPaintMs != nil || settled,
        paneSizeMissingSince: geometry == nil ? paneSizeMissingSince : nil)
    }
    lastTickAt = t
    lastTickWasPainted = firstPaintMs != nil
    followTheme(at: t)
    stepSwipeGuard(at: t)
    if geometry == nil {
      let size = PaneSize.read(fd: STDOUT_FILENO)
      lastPaneRead = size
      paneSizeMissingSince = size == nil || size!.isRexDefault ? paneSizeMissingSince ?? t : nil
      let opened = gate.observe(size, at: t)
      // The first paint waits a little for the terminal's colours, so that it is not painted in others.
      let waitingForTheme = waitsForTheme(isComplete: themeWatcher.isComplete, queriedAt: themeFirstQueriedAt, at: t)
      waitingFor =
        size == nil ? "a pane size" : size!.isRexDefault ? "a size other than Rex's 80x24 default"
        : opened == nil ? "the size to hold still" : waitingForTheme ? "the theme" : waitingFor
      guard let opened, !waitingForTheme else {
        // A real size that has not settled yet: build the page for it now, so it is ready if the gate opens on it.
        if !waitingForTheme, let size, !size.isRexDefault, !ViewerGeometry(pane: size, scale: scale).isTooSmall {
          prepare(for: size, at: t)
        }
        writeDebugState(at: t)
        return
      }
      if waitsForCachedDiagrams(on: opened, at: t) {
        waitingFor = "diagrams being read from the disk cache"
        writeDebugState(at: t)
        return
      }
      realSizeSeenAt = gate.watchedSince
      useLaunchScale(at: t)
      apply(opened)
    } else {
      // The display scale is measured off the main thread, as it can take tens of milliseconds, once a second (every
      // few seconds while the loop rests, and at once after a new pane size). As for the theme's query, a resting
      // loop's frame a little early for it counts.
      if t - lastScaleCheck >= loop.rate.scaleCheckSeconds - loop.rate.leeway, !isMeasuringScale {
        lastScaleCheck = t
        isMeasuringScale = true
        DispatchQueue.global(qos: .utility).async { @Sendable [weak self] in
          let measured = DisplayScale.measure()
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              guard let self else { return }
              self.isMeasuringScale = false
              self.finishedScaleCheck = .some(measured)
              // The next frame takes a new scale; an unchanged one waits for it.
              if DisplayScale.afterCheck(current: self.scale, measured: measured?.scale) != self.scale { self.wake() }
            }
          }
        }
      }
      var scaleChanged = false
      if let check = finishedScaleCheck {
        finishedScaleCheck = nil
        let next = DisplayScale.afterCheck(current: scale, measured: check?.scale)
        scaleChanged = next != scale
        scale = next
        // Frames follow the refreshes of the display Rex's window is on.
        followDisplay(check?.display)
      }
      // A changed scale is handled exactly like a changed pane size.
      let size = PaneSize.read(fd: STDOUT_FILENO)
      lastPaneRead = size ?? lastPaneRead
      if let size, scaleChanged || size != geometry?.pane {
        // A pane moved to a display of another scale gets a new size from Rex: the next frame measures the scale.
        if !scaleChanged { lastScaleCheck = min(lastScaleCheck, t - 60) }
        inputTrace?.recordSize(size)
        apply(size)
      }
    }
    if firstPaintMs == nil, geometry != nil {
      waitingFor = tooSmall ? "a pane large enough to draw in" : activePage == nil ? "a page" : "a frame with a tile"
    }
    var waitsForTerminal = false
    if !tooSmall, let geometry, let page = activePage {
      syncScrollBounds()
      // While `G` heads for the end, the end is where the reader wants to be.
      if scheduler.follower.isFollowing { readerPlace.forget() }
      // No idle layout of pages about to be replaced, nor in the frame that first shows input.
      let layoutStart = monotonicSeconds()
      let ranLayout = scheduler.frame(
        page: page, other: pages[1 - mode.pageIndex], scroll: &scroll, viewHeightPx: geometry.viewHeightPx,
        needsCatchUp: needsCatchUp || readerPlace.isPending,
        isIdle: lastTickWasIdle && !scroll.isAnimating && incoming == nil && !inputSinceLastTick,
        frameSeconds: frameSeconds, at: t)
      settlePendingPlace()
      // Layout of incoming pages shares the frame's layout time with the shown page's, which comes first.
      let incomingSeconds = Self.incomingLayoutSeconds * LayoutScheduler.frameShare(frameSeconds: frameSeconds)
      stepIncoming(at: t, layoutSeconds: incomingSeconds - (monotonicSeconds() - layoutStart))
      // Frames that lay out pages are left out of the frame-work figures, as urgent layout has its own allowance.
      frameIsMeasured = !ranLayout && incoming == nil
      stepSelectionAutoscroll()
      // The page stays where it is behind the diagram viewer: no search moves it meanwhile.
      if diagramViewer == nil { stepFind(at: t) }
      stepDiagramGrab(at: t)
      stepBlockSlide(at: t)
      stepCodeIndicator(at: t)
      stepDiagramViewer(at: t)
      if terminal.isWriting {
        // The terminal has not taken the last frame yet (Rex stops reading while it takes in tiles): this frame is
        // skipped, so frames and their tiles do not pile up behind it. Its commands go with the next frame.
        waitsForTerminal = true
        frameMovedView = false
        lastTickWasIdle = false
      } else {
        draw(at: t)
      }
    } else {
      frameIsMeasured = false
    }
    inputSinceLastTick = false
    if !waitsForTerminal {
      terminal.write(pending)
      pending = ""
    }
    if frameIsMeasured, frameMovedView { frameWork.record(seconds: monotonicSeconds() - t) }
    writeDebugState(at: t)
  }

  /// Whether this frame left work for the next ones (the loop's rate, Viewer+Loop.swift): a visible tile waiting for
  /// layout, commands or a frame the terminal has not taken yet, a frame just written or a tile just prepared (the next
  /// frame looks again), `G` heading for the end, or a debug state not written yet.
  private var frameWorkLeft: Bool {
    (needsCatchUp && !tooSmall) || !pending.isEmpty || terminal.isWriting || frameWasWritten || preparedTile
      || scheduler.follower.isFollowing || debugWriter?.isBehind == true
  }

  /// Builds the page for `size` before the gate opens. Nothing is drawn.
  private func prepare(for size: PaneSize, at t: Double) {
    useLaunchScale(at: t)
    if pagesBuiltFor != PageBuild(widthPx: size.widthPx, scale: scale) { rebuildPages(widthPx: size.widthPx) }
  }

  /// Whether the first paint waits, at most `cachedDiagramWait` from when it first could have been painted, for a
  /// diagram in the first screen that is being read from the disk cache: it arrives in a few milliseconds, and the page
  /// is then first painted with its picture instead of an empty box. A diagram that has to be drawn is not waited for.
  /// The page for `size` is built first if it is not yet; when the diagram arrives it is built again (`diagramsReady`).
  private func waitsForCachedDiagrams(on size: PaneSize, at t: Double) -> Bool {
    let geometry = ViewerGeometry(pane: size, scale: scale)
    guard !geometry.isTooSmall else { return false }
    prepare(for: size, at: t)
    guard let page = activePage, page.isReadingDiagram(aboveY: Double(geometry.viewHeightPx)) else { return false }
    let since = cachedDiagramWaitStart ?? t
    cachedDiagramWaitStart = since
    return t - since < Self.cachedDiagramWait
  }

  /// The longest the first paint waits for diagrams read from the disk cache.
  static let cachedDiagramWait = 0.15

  /// Takes the scale measured at launch, the first time one is needed.
  private func useLaunchScale(at t: Double) {
    guard lastScaleCheck == -.infinity else { return }
    let reading = launchScale.value()
    scale = reading?.scale ?? DisplayScale.fallback
    followDisplay(reading?.display)
    lastScaleCheck = t
  }

  // MARK: Size and pages

  /// Lays the viewer out for `size` and the current scale. A new width or scale rebuilds the pages, keeping the place.
  private func apply(_ size: PaneSize) {
    let newGeometry = ViewerGeometry(pane: size, scale: scale)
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
    scrollbar.trackTopPx = newGeometry.viewTopPx
    scrollbar.trackHeightPx = newGeometry.viewHeightPx
    if pagesBuiltFor != PageBuild(widthPx: size.widthPx, scale: scale) { rebuildPages(widthPx: size.widthPx) }
    syncScrollBounds()
  }

  /// Makes the pages again for `widthPx` and the current scale, deleting every tile, and keeps the reader's place.
  private func rebuildPages(widthPx: Int) {
    // Taken without laying out the shown page, which is about to go.
    let anchor = activePage == nil ? nil : placeToKeep()
    let oldPage = activePage
    var sameText = true
    // Pages on their way were made for the old width; the latest text and theme are taken now instead.
    if let latest = changes.takeHeld() ?? incoming?.change {
      sameText = latest.document.source == document.source
      take(latest)
    } else {
      keepCodeOffsets()
    }
    incoming = nil
    deleteAllTiles()
    pages = [nil, nil]
    pagesBuiltFor = PageBuild(widthPx: widthPx, scale: scale)
    cache = TileCache(budgetBytes: Self.tileBudgetBytes, tileBytes: widthPx * TileRasterizer.tileHeightPx * 4)
    // A new width, as while a divider is dragged, makes a page per frame: build only through a little past the
    // reader's place, and leave the rest to layout as it goes.
    let page = page(for: mode, initialLines: anchor.map { max(Self.rebuildLinesPastPlace, $0.line + Self.rebuildLinesPastPlace) })
    if sameText { carrySelection(from: oldPage, to: page) }
    guard let anchor else { return }
    restore(anchor, on: page)
  }

  /// Puts the view at `place` on `page`. Up to `syncPlaceSeconds` of layout runs at once, which is all a place near the
  /// laid-out part needs; a place further down is shown at its estimated position and set exactly by
  /// `settlePendingPlace` once budgeted layout reaches it, so no frame stalls for long.
  func restore(_ place: SourceAnchor, on page: Page) {
    let viewHeight = geometry?.viewHeightPx ?? 0
    let isLaidOut = { self.placeIsLaidOut(place, on: page, viewHeightPx: viewHeight) }
    layOut(page, until: isLaidOut, forAtMost: Self.syncPlaceSeconds, clock: monotonicSeconds)
    syncScrollBounds()
    let exact = isLaidOut()
    scroll.jump(to: exact ? place.y(in: page) : place.estimatedY(in: page), animated: false)
    readerPlace.placed(place, pending: !exact, estimateOffset: scroll.clampedOffset)
  }

  /// Sets the pending place exactly once the shown page is laid out through it, adding any relative scrolling done
  /// meanwhile. It waits for a spring moving the view (a key pressed meanwhile) to come to rest.
  private func settlePendingPlace() {
    guard readerPlace.isPending, !scroll.isAnimating, let place = readerPlace.wanted, let page = activePage,
      let geometry, placeIsLaidOut(place, on: page, viewHeightPx: geometry.viewHeightPx)
    else { return }
    let y = readerPlace.settle(placeY: place.y(in: page), viewOffset: scroll.clampedOffset)
    syncScrollBounds()
    scroll.jump(to: y, animated: false)
    // Keeping the place is not the reader scrolling: no scrollbar flash.
    lastDrawnOffset = nil
  }

  /// Whether `page` is laid out through `place` and a view below it, so the place is exact and its tiles drawable.
  func placeIsLaidOut(_ place: SourceAnchor, on page: Page, viewHeightPx: Int) -> Bool {
    canSwapIn(
      placeEndY: page.y(forSourceLine: place.line + 1), viewHeightPx: viewHeightPx,
      laidOutHeightPx: page.laidOutHeightPx, isLayoutComplete: page.isLayoutComplete, isAnimating: false)
  }

  /// The layout a mode switch or a new width may do at once, before the rest goes to budgeted steps.
  static let syncPlaceSeconds = 0.016
  /// Source lines built past the reader's place when the pages are made again for a new width.
  static let rebuildLinesPastPlace = 300

  /// Ends what moves the view on its own (following the end, a pending place): the reader scrolled, so the view is
  /// their place now.
  func cancelMotion() {
    scheduler.follower.cancel()
    readerPlace.forget()
    inputSinceLastTick = true
  }

  /// A relative scroll (keys, wheel, a gesture that moved the page): it ends `G`'s follow like any scroll, but a place
  /// still pending is kept, and the scroll is added to it once it is reached.
  private func noteRelativeScroll() {
    scheduler.follower.cancel()
    readerPlace.scrolledRelatively()
    inputSinceLastTick = true
  }

  /// A code block scrolled sideways: input, so the next frame gets no idle layout. The view did not move.
  func noteCodeInput() { inputSinceLastTick = true }

  /// Deletes every tile image and forgets what the terminal shows of the page.
  func deleteAllTiles() {
    for id in cache.removeAll() { pending += Kitty.deleteImage(id: id) }
    tilePainter.removeAll()
    placedTiles = []
    staleTiles = []
    tileRetry.removeAll()
    lastFrame = nil
    needsCatchUp = false
  }

  /// Forgets pages built before the gate opened, so they are built again: nothing is on screen yet.
  func dropPreparedPages() {
    pages = [nil, nil]
    pagesBuiltFor = nil
  }

  var activePage: Page? { pages[mode.pageIndex] }

  /// The shown page's position under pane position (`x`, `y`); nil outside the page area.
  func pagePoint(x: Int, y: Int) -> (x: Double, y: Double)? {
    guard let geometry, y >= geometry.viewTopPx, y < geometry.viewTopPx + geometry.viewHeightPx else { return nil }
    return (Double(x), scroll.offset.rounded() + Double(y - geometry.viewTopPx))
  }

  /// The page for `mode`, built now when it is not yet.
  private func page(for mode: ViewMode, initialLines: Int? = nil) -> Page {
    if let page = pages[mode.pageIndex] { return page }
    let page = makePage(mode, document: document, theme: theme, initialLines: initialLines)
    pages[mode.pageIndex] = page
    giveCodeOffsets(to: page)
    return page
  }

  /// A page of `document` in `theme` for the pages' width and the current scale. Its images come from `images`.
  func makePage(_ mode: ViewMode, document: Document, theme: Theme, initialLines: Int? = nil) -> Page {
    let widthPx = pagesBuiltFor?.widthPx ?? geometry?.pane.widthPx ?? 1
    let metrics = LayoutMetrics(widthPx: widthPx, scale: scale, zoom: zoom)
    let page: Page
    switch mode {
    case .preview:
      page = Page(
        preview: document, theme: theme, metrics: metrics, images: images, highlights: highlights,
        diagrams: diagrams, initialLines: initialLines)
    case .raw:
      page = Page(raw: document, theme: theme, metrics: metrics, initialLines: initialLines)
    }
    page.onHighlightsReady = { [weak self, weak page] in
      guard let self, let page else { return }
      highlightsReady(on: page)
    }
    page.onImagesReady = { [weak self, weak page] in
      guard let self, let page else { return }
      imagesReady(on: page)
    }
    page.onDiagramsReady = { [weak self, weak page] in
      guard let self, let page else { return }
      diagramsReady(on: page)
    }
    return page
  }

  /// The scroll model's bounds from the view and the page, whose height grows or shrinks as layout proceeds.
  func syncScrollBounds() {
    guard let geometry, let page = activePage else { return }
    scroll.viewHeight = Double(geometry.viewHeightPx)
    scroll.rowHeight = Double(geometry.cellHeightPx)
    scroll.maxOffset = Double(max(0, page.heightPx - geometry.viewHeightPx))
  }

  func switchMode(to target: ViewMode) {
    guard target != mode, activePage != nil else { return }
    clearSelection()
    // The hovered link is on the page being left.
    setHoveredLink(nil)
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

  /// Diagrams drawn for a page that shows them as code change their blocks' heights: new pages replace the shown ones
  /// at the reader's place, as for a file change. Before the gate opens the pages are simply made again. A page no
  /// longer shown or on its way is left alone.
  private func diagramsReady(on page: Page) {
    guard pages.contains(where: { $0 === page }) || isIncoming(page) else { return }
    guard geometry != nil else {
      dropPreparedPages()
      return
    }
    submit(latest)
  }

  private func isIncoming(_ page: Page) -> Bool {
    incoming?.pages.contains { $0 === page } ?? false
  }

  /// `rects` of page `pageIndex` changed: their tiles are drawn again, and a sliding block's picture over any of them
  /// goes (`endBlockSlide`).
  func invalidate(_ rects: [CGRect], pageIndex: Int) {
    endBlockSlide(touching: rects, pageIndex: pageIndex)
    redrawTiles(rects, pageIndex: pageIndex)
  }

  /// Draws the tiles under `rects` of page `pageIndex` again, leaving a sliding block's picture as it is.
  func redrawTiles(_ rects: [CGRect], pageIndex: Int) {
    if !rects.isEmpty { wake() }
    tilePainter.markChanged(rects, pageIndex: pageIndex)
    let (stale, deleted) = invalidateTiles(covering: rects, pageIndex: pageIndex, cache: &cache, placed: placedTiles)
    staleTiles.formUnion(stale)
    for id in deleted { pending += Kitty.deleteImage(id: id) }
  }

  // Theme, file changes and replacing the pages: Viewer+Replacement.swift.

  // MARK: Drawing

  private struct FrameKey: Equatable {
    var geometry: ViewerGeometry
    var pageIndex: Int
    var slices: [Slice]
    var tiles: [UInt32]
    var bar, progress: UInt32
    var progressWidthPx: Int
    var thumb: UInt32?
    var thumbTopPx: Int
    var notice: String?
    var backdrop: UInt32?
    var backdropHeightPx: Int
    var backdropBottomStartPx: Int
    var backdropBottomHeightPx: Int
    var footer: UInt32?
    var footerX, footerY: Int
    var findPanel: UInt32?
    var findPanelX, findPanelY: Int
    var codeCopy: UInt32?
    var codeCopyX, codeCopyY: Int
    var diagram, diagramControls, diagramClose: FrameImage?
    var blockSlide, blockSlideThumb: FrameImage?
  }

  private func draw(at t: Double) {
    frameMovedView = false
    guard let geometry, let layout = chromeLayout, let page = activePage else { return }
    _ = scroll.step(to: t)
    // The page at `clampedOffset`, shifted by `overscroll`.
    let offset = Int((scroll.clampedOffset + scroll.overscroll).rounded())
    let movesView = lastDrawnOffset.map { $0 != offset } ?? false
    if movesView { scrollbar.noteScroll(at: t) }
    lastDrawnOffset = offset

    let pageIndex = mode.pageIndex
    // A missing file shows no page: `File not found` instead, under the bar.
    let notice = fileMissing ? fileNotFoundNotice(geometry: geometry, color: theme.muted) : nil
    // The diagram viewer covers the page area: no tile is placed, so none is made, while it is open.
    let isViewingDiagram = diagramViewer != nil && notice == nil
    // While the reader's place is pending, the view is only at an estimate: no page is drawn there (see below).
    let planned = fileMissing || readerPlace.isPending || isViewingDiagram ? [] : planFrame(
      offsetPx: offset, viewHeightPx: geometry.viewHeightPx, pageHeightPx: page.heightPx,
      tileHeightPx: TileRasterizer.tileHeightPx, cellHeightPx: geometry.cellHeightPx, firstRow: geometry.pageTop.row,
      firstRowOffsetPx: geometry.pageTop.offsetPx)
    let visible = Set(planned.map { TileKey(page: pageIndex, index: $0.tileIndex) })
    tilePainter.keepOnly(visible)
    // Tiles cover only the page's drawn columns; the cache keeps at least the view's tiles and one ahead each way.
    let tileColumns = page.drawnColumns
    cache.capacity = tileCacheCapacity(
      budgetBytes: Self.tileBudgetBytes, tileBytes: tileColumns.count * TileRasterizer.tileHeightPx * 4,
      viewHeightPx: geometry.viewHeightPx, tileHeightPx: TileRasterizer.tileHeightPx)
    // A slice shows when its tile can be had: made now, or kept from before (stale pixels beat none).
    var slices: [Slice] = [], tileIDs: [UInt32] = []
    needsCatchUp = false
    if readerPlace.isPending, !fileMissing, !isViewingDiagram, let last = lastFrame, last.pageIndex == pageIndex {
      // The last frame's tiles of this page stay where they were until the place is reached; after a mode switch
      // (other page) or a new width (tiles deleted) the page area stays background instead.
      slices = last.slices
      tileIDs = last.tiles
    }
    // A frame that scrolls the view makes its tiles within `tileStartSeconds` (`startsTile`). The tiles it leaves are
    // made by the next frames and show blank meanwhile, as tiles waiting for layout do, or stale while they have an
    // image.
    let scrolls = movesView && lastFrame.map { $0.pageIndex == pageIndex && $0.geometry == geometry } == true
    let tilesStart = monotonicSeconds()
    var madeTile = false
    for slice in planned {
      let key = TileKey(page: pageIndex, index: slice.tileIndex)
      if needsTile(key) {
        if !canDrawTile(index: key.index, laidOutHeightPx: page.laidOutHeightPx, isLayoutComplete: page.isLayoutComplete) {
          needsCatchUp = true
        } else if startsTile(
          scrolls: scrolls, madeOne: madeTile, elapsed: monotonicSeconds() - tilesStart, limit: Self.tileStartSeconds),
          tileRetry.mayMake(key, at: t)
        {
          makeTile(key, protecting: visible, at: t)
          madeTile = true
        }
      } else {
        cache.touch(key, at: t)
      }
      guard let id = cache.imageID(for: key) else { continue }
      slices.append(slice)
      tileIDs.append(id)
    }

    if firstPaintMs == nil, slices.isEmpty {
      waitingFor =
        fileMissing ? "the file (File not found)"
        : readerPlace.isPending ? "layout to reach the reader's place"
        : needsCatchUp ? "layout to reach a visible tile"
        : planned.isEmpty
          ? "a visible part of the page (page \(page.heightPx) px, view \(geometry.viewHeightPx) px, offset \(offset))"
        : "visible tiles to be made"
    }

    // Chrome.
    let paneWidth = geometry.pane.widthPx
    let barSpec = BarSpec(
      widthPx: paneWidth, heightPx: layout.barHeightPx, path: shownPath, mode: mode, theme: theme, scale: scale,
      note: barNoteShown(at: t),
      // Rex sends nothing for Cmd pressed alone, so it is read from the system each frame.
      hover: barHoverDrawn(barPointer.hover, commandHeld: NSEvent.modifierFlags.contains(.command)))
    show(&bar, .bar, barSpec, at: t) {
      ChromeRenderer.bar(
        layout: layout, widthPx: $0.widthPx, path: $0.path, mode: $0.mode, theme: $0.theme, scale: $0.scale,
        note: $0.note, hover: $0.hover)
    }
    let progressSpec = layout.progressHeightPx > 0
      ? ProgressSpec(widthPx: paneWidth, heightPx: layout.progressHeightPx, theme: theme) : nil
    show(&progress, .progress, progressSpec, at: t) {
      ChromeRenderer.progressStrip(widthPx: $0.widthPx, heightPx: $0.heightPx, theme: $0.theme)
    }
    let thumbLength = thumbLengthPx(of: page)
    let thumbTop = scrollbar.thumbTopPx(offset: scroll.clampedOffset, maxOffset: scroll.maxOffset, thumbLength: thumbLength)
    let thumbSpec = fileMissing || isViewingDiagram
      ? nil : ThumbSpec(lengthPx: thumbLength, opacityStep: scrollbar.opacityStep(at: t), theme: theme, scale: scale)
    show(&thumb, .thumb, thumbSpec, at: t) {
      ChromeRenderer.thumb(lengthPx: $0.lengthPx, scale: $0.scale, theme: $0.theme, opacityStep: $0.opacityStep)
    }
    // Where overscroll pulls the page's top down, and below a page shorter than the page area, the gap shows the page's
    // own background, not the terminal's. The image is as tall as the page area, which the biggest gap never exceeds.
    let backdropMaxPx = max(
      Int((Double(geometry.viewHeightPx) * ScrollModel.maxStretchFraction).rounded(.up)), geometry.viewHeightPx) + 1
    // Behind the diagram viewer, the page's background fills the whole page area.
    let gaps =
      isViewingDiagram
      ? BackdropGaps(topPx: geometry.viewHeightPx, bottomStartPx: geometry.viewHeightPx, bottomPx: 0)
      : notice == nil
        ? backdropGaps(
          offsetPx: offset, viewHeightPx: geometry.viewHeightPx, pageHeightPx: page.heightPx, maxTopPx: backdropMaxPx)
        : BackdropGaps(topPx: 0, bottomStartPx: geometry.viewHeightPx, bottomPx: 0)
    let gapPx = gaps.topPx
    let (bottomRow, bottomOffsetY) = cellPosition(
      ofPx: geometry.viewTopPx + gaps.bottomStartPx, cellPx: geometry.cellHeightPx)
    // Made when first needed and kept, so only a pull on the page's top, a short page or margins beside the tiles (a
    // pane much wider than the page's content column) pay for it; a stale one is made again then. As wide as the
    // widest part it fills.
    let hasMargins = tileColumns.count < paneWidth
    let backdropSpec = gapPx > 0 || gaps.bottomPx > 0 || hasMargins
      ? BackdropSpec(
        widthPx: backdropWidthPx(paneWidthPx: paneWidth, tileColumns: tileColumns), heightPx: backdropMaxPx,
        theme: theme)
      : backdrop.spec
    showFilled(&backdrop, .backdrop, backdropSpec, at: t) {
      TileRasterizer.fillBackground(of: $0.theme, widthPx: $0.widthPx, heightPx: $0.heightPx, into: $1)
    }
    // While a link is hovered, a small box at the page area's bottom says where it leads (and that it opens with Cmd).
    // Rendered again only when the link, the pane's width, the scale or the theme changes.
    let footerSpec = isViewingDiagram ? nil : footerSpecShown(notice: notice, paneWidthPx: paneWidth)
    if footerSpec == nil { footerSize = nil }
    show(&footer, .footer, footerSpec, at: t) {
      let image = ChromeRenderer.linkFooter(
        destination: $0.destination, hint: $0.hint, hintActive: $0.hintActive, maxWidthPx: $0.maxWidthPx,
        theme: $0.theme, scale: $0.scale)
      footerSize = (image.width, image.height)
      return image
    }
    var footerID: UInt32?, footerPlace = (x: 0, y: 0)
    if let size = footerSize, footerSpec != nil, let id = footer.imageID {
      let place = linkFooterPlace(
        widthPx: size.widthPx, heightPx: size.heightPx, paneHeightPx: geometry.pane.rows * geometry.cellHeightPx,
        rightLimitPx: scrollbar.thumbLeftPx, insetPx: Int((8 * scale).rounded()), pointer: links.pointer)
      footerID = id
      footerPlace = (place.x, place.y)
    }
    // While find is open, its panel floats at the page area's top right, above everything else. Rendered again only when
    // its text, the hovered button, its size or place, the scale or the theme changes.
    let panelLayout = notice == nil ? findPanelLayout : nil
    let panelSpec = panelLayout.map {
      FindPanelSpec(
        layout: $0, content: findPanelContent(), hover: barPointer.panel.flatMap { $0.isButton ? $0 : nil }, theme: theme,
        scale: scale)
    }
    show(&findPanel, .findPanel, panelSpec, at: t) {
      ChromeRenderer.findPanel(layout: $0.layout, content: $0.content, hover: $0.hover, theme: $0.theme, scale: $0.scale)
    }
    let panelID = panelSpec == nil ? nil : findPanel.imageID
    // While the pointer is over a code block, a small copy button sits in its top right corner, as its own image: it is
    // rendered again only when its look (normal, hovered, copied), the scale or the theme changes, never for a move.
    let copySpec = isViewingDiagram ? nil : codeCopySpecShown(notice: notice, at: t)
    if copySpec == nil { codeCopySize = nil }
    show(&codeCopyButton, .codeCopy, copySpec, at: t) {
      let image = ChromeRenderer.codeCopyButton(state: $0.state, icon: $0.icon, theme: $0.theme, scale: $0.scale)
      codeCopySize = (image.width, image.height)
      return image
    }
    var copyID: UInt32?, copyPlace = (x: 0, y: 0)
    if let size = codeCopySize, copySpec != nil, let id = codeCopyButton.imageID, let rect = codeCopyButtonRect() {
      copyID = id
      copyPlace = (Int(rect.maxX) - size.widthPx, Int(rect.minY))
    }
    // The diagram viewer's picture, moved by placing it again, and its controls, rendered again only when what they show
    // changes.
    let viewerLayout = isViewingDiagram ? diagramViewerLayout : nil
    let controlsSpec = diagramControlsSpec(layout: viewerLayout)
    show(&diagramControls, .diagramControls, controlsSpec, at: t) {
      ChromeRenderer.diagramControls(
        layout: $0.layout, zoomLabel: $0.zoomLabel, hover: $0.hover, theme: $0.theme, scale: $0.scale)
    }
    let closeSpec = diagramCloseSpec(layout: viewerLayout)
    show(&diagramClose, .diagramClose, closeSpec, at: t) {
      ChromeRenderer.diagramCloseButton(layout: $0.layout, isHovered: $0.isHovered, theme: $0.theme, scale: $0.scale)
    }
    let diagramImage = isViewingDiagram ? diagramViewerFrameImage() : nil
    let controlsImage = viewerLayout.flatMap { layout in
      diagramControls.imageID.map { wholeImage(id: $0, box: layout.pill) }
    }
    let closeImage = viewerLayout.flatMap { layout in
      diagramClose.imageID.map { wholeImage(id: $0, box: layout.closeButton) }
    }
    // A wide code block or diagram sliding sideways, over the tiles, and its indicator over it: placed again for each
    // step.
    let slideImage =
      isViewingDiagram || notice != nil || readerPlace.isPending
      ? nil
      : blockSlideFrameImage(pageIndex: pageIndex, offsetPx: offset, visible: visible, needsTile: needsTile)
    let slideThumb = slideImage == nil ? nil : blockSlideThumb(at: t)
    let slideThumbSpec = slideThumb.flatMap {
      SlideThumbSpec(
        widthPx: Int($0.rect.width), heightPx: Int($0.rect.height), opacityStep: $0.step, theme: theme)
    }
    show(&blockSlideThumbSlot, .blockSlideThumb, slideThumbSpec, at: t) {
      ChromeRenderer.sidewaysThumb(widthPx: $0.widthPx, heightPx: $0.heightPx, theme: $0.theme, opacityStep: $0.opacityStep)
    }
    let slideThumbImage = slideThumb.flatMap { thumb in
      blockSlideThumbSlot.imageID.flatMap {
        pagePlacement(
          id: $0, rect: thumb.rect, sourceX: 0, pageOffsetPx: offset, viewTopPx: geometry.viewTopPx,
          viewHeightPx: geometry.viewHeightPx)
      }
    }
    guard let barID = bar.imageID else {
      if firstPaintMs == nil { waitingFor = "the bar image" }
      return
    }
    let fraction = scroll.maxOffset > 0 ? min(max(scroll.clampedOffset / scroll.maxOffset, 0), 1) : 1
    let progressWidth = progress.imageID == nil ? 0 : Int((fraction * Double(paneWidth)).rounded())

    let key = FrameKey(
      geometry: geometry, pageIndex: pageIndex, slices: slices, tiles: tileIDs, bar: barID, progress: progress.imageID ?? 0,
      progressWidthPx: progressWidth, thumb: thumb.imageID, thumbTopPx: thumbTop, notice: notice,
      backdrop: backdrop.imageID, backdropHeightPx: gapPx, backdropBottomStartPx: gaps.bottomStartPx,
      backdropBottomHeightPx: gaps.bottomPx, footer: footerID, footerX: footerPlace.x, footerY: footerPlace.y,
      findPanel: panelID, findPanelX: Int(panelLayout?.box.minX ?? 0), findPanelY: Int(panelLayout?.box.minY ?? 0),
      codeCopy: copyID, codeCopyX: copyPlace.x, codeCopyY: copyPlace.y, diagram: diagramImage,
      diagramControls: controlsImage, diagramClose: closeImage, blockSlide: slideImage,
      blockSlideThumb: slideThumbImage)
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
        cellWidthPx: geometry.cellWidthPx, cellHeightPx: geometry.cellHeightPx, barHeightPx: layout.barHeightPx,
        progressHeightPx: layout.progressHeightPx,
        thumbWidthPx: scrollbar.thumbWidthPx, thumbLengthPx: thumbLength, commands: pending,
        tileX: tileColumns.lowerBound, tileWidthPx: tileColumns.count, pageAreaHeightPx: geometry.viewHeightPx,
        backdrop: backdrop.imageID, backdropRow: geometry.pageTop.row, backdropOffsetY: geometry.pageTop.offsetPx,
        backdropHeightPx: gapPx, backdropBottomRow: bottomRow, backdropBottomOffsetY: bottomOffsetY,
        backdropBottomHeightPx: gaps.bottomPx, footer: footerID, footerWidthPx: footerSize?.widthPx ?? 0,
        footerHeightPx: footerSize?.heightPx ?? 0, footerX: footerPlace.x, footerY: footerPlace.y, findPanel: panelID,
        findPanelWidthPx: Int(panelLayout?.box.width ?? 0), findPanelHeightPx: Int(panelLayout?.box.height ?? 0),
        findPanelX: Int(panelLayout?.box.minX ?? 0), findPanelY: Int(panelLayout?.box.minY ?? 0), codeCopy: copyID,
        codeCopyWidthPx: codeCopySize?.widthPx ?? 0, codeCopyHeightPx: codeCopySize?.heightPx ?? 0,
        codeCopyX: copyPlace.x, codeCopyY: copyPlace.y, diagram: diagramImage, diagramControls: controlsImage,
        diagramClose: closeImage, blockSlide: slideImage, blockSlideThumb: slideThumbImage)
      let (output, placed) = encodeFrame(input)
      pending = output
      placedTiles = placed
      lastFrame = key
      frameWasWritten = true
      frameMovedView = movesView
      if firstPaintMs == nil, !slices.isEmpty, let startTime {
        firstPaintMs = (Date().timeIntervalSince1970 - startTime) * 1000
        firstPaintAfterSizeMs = realSizeSeenAt.map { (monotonicSeconds() - $0) * 1000 }
        waitingFor = nil
      }
      if diagrams.holdsRenderer, !slices.isEmpty {
        // After this frame's write: the web view's making waits for the main queue.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.diagrams.holdsRenderer = false } }
      }
      if diagramsShownMs == nil, !slices.isEmpty, page.showsDrawnDiagrams, let startTime {
        diagramsShownMs = (Date().timeIntervalSince1970 - startTime) * 1000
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
    let neighbours = [last + 1, first - 1].filter { $0 >= 0 && $0 < count }.map { TileKey(page: mode.pageIndex, index: $0) }
    // Neither neighbour may evict the other (the cache has room for both: `tileCacheCapacity`).
    let protected = visible.union(neighbours)
    for key in neighbours {
      guard needsTile(key), tileRetry.mayMake(key, at: t),
        canDrawTile(index: key.index, laidOutHeightPx: page.laidOutHeightPx, isLayoutComplete: page.isLayoutComplete)
      else { continue }
      makeTile(key, protecting: protected, at: t)
      preparedTile = true
    }
  }

  private func needsTile(_ key: TileKey) -> Bool {
    cache.imageID(for: key) == nil || staleTiles.contains(key)
  }

  /// Draws tile `key`, the page's drawn columns only, into shared memory and queues its transmission under a new image
  /// id.
  private func makeTile(_ key: TileKey, protecting protected: Set<TileKey>, at t: Double) {
    guard let page = pages[key.page], pagesBuiltFor != nil else { return }
    let columns = page.drawnColumns
    let widthPx = columns.count
    // Nil once the viewer is leaving, when nothing more is made, or when the shared memory could not be made, which
    // counts as a loss so a failing system is not asked every frame.
    let background = TileRasterizer.backgroundPattern(of: page.theme)
    guard
      let name = terminal.shareTile(
        widthPx: widthPx, heightPx: TileRasterizer.tileHeightPx, background: background, at: t,
        fill: { object, isBackgroundFilled in
          tilePainter.paint(
            page: page, key: key, originX: columns.lowerBound, widthPx: widthPx, into: object,
            isBackgroundFilled: isBackgroundFilled)
        })
    else {
      if tileRetry.failed(key, at: t) {
        ViewerLog.write("tile \(key.index) of page \(key.page) cannot be made; retrying it every 2 s")
      }
      return
    }
    let id = newImageID()
    pending += Kitty.transmitShared(id: id, width: widthPx, height: TileRasterizer.tileHeightPx, shmName: name)
    staleTiles.remove(key)
    for old in cache.insert(key, imageID: id, protected: protected, at: t) {
      pending += Kitty.deleteImage(id: old)
      placedTiles.remove(old)
    }
  }

  /// Uploads `spec`'s image into `slot` when it changed, deleting the image it replaces. While `part` is paused
  /// (`chromeRetry`) the slot keeps what it holds.
  private func show<Spec: Equatable>(
    _ slot: inout ChromeSlot<Spec>, _ part: ChromePart, _ spec: Spec?, at t: Double, render: (Spec) -> CGImage
  ) {
    guard spec == nil || chromeRetry.mayMake(part, at: t) else { return }
    let (upload, delete) = slot.show(spec) { newImageID() }
    if let delete { pending += Kitty.deleteImage(id: delete) }
    guard let upload, let spec else { return }
    let image = render(spec)
    let bytes = ChromeRenderer.straightRGBA(image)
    guard
      let name = terminal.share(widthPx: image.width, heightPx: image.height, at: t, fill: { buffer in
        bytes.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
      })
    else {
      _ = slot.forget(imageID: upload)
      chromeLost(part, at: t, reason: "cannot be made")
      return
    }
    pending += Kitty.transmitShared(id: upload, width: image.width, height: image.height, shmName: name)
  }

  /// Like `show`, for an image that is one solid colour: `fill` writes its pixels straight into the shared memory, with no
  /// image to render and convert first, which matters for one as large as the backdrop.
  private func showFilled<Spec: Equatable & ImageSized>(
    _ slot: inout ChromeSlot<Spec>, _ part: ChromePart, _ spec: Spec?, at t: Double,
    fill: (Spec, UnsafeMutableRawPointer) -> Void
  ) {
    guard spec == nil || chromeRetry.mayMake(part, at: t) else { return }
    let (upload, delete) = slot.show(spec) { newImageID() }
    if let delete { pending += Kitty.deleteImage(id: delete) }
    guard let upload, let spec else { return }
    guard
      let name = terminal.share(widthPx: spec.widthPx, heightPx: spec.heightPx, at: t, fill: { fill(spec, $0) })
    else {
      _ = slot.forget(imageID: upload)
      chromeLost(part, at: t, reason: "cannot be made")
      return
    }
    pending += Kitty.transmitShared(id: upload, width: spec.widthPx, height: spec.heightPx, shmName: name)
  }

  /// Chrome image `part` was lost or could not be made: re-uploads pause after repeated losses, logged once.
  func chromeLost(_ part: ChromePart, at t: Double, reason: String) {
    if chromeRetry.failed(part, at: t) {
      ViewerLog.write("the \(part) image \(reason); retrying it every 2 s")
    }
  }

  /// Whether chrome image `part` may be made at `t`: it is not paused after repeated losses.
  func mayMakeChrome(_ part: ChromePart, at t: Double) -> Bool { chromeRetry.mayMake(part, at: t) }

  func newImageID() -> UInt32 {
    defer { nextImageID &+= 1 }
    return nextImageID
  }

  /// Queues `commands` for the terminal, written with the next frame.
  func appendPending(_ commands: String) {
    pending += commands
    wake()
  }

  /// A whole chrome image `id` placed at `box`'s top-left corner.
  private func wholeImage(id: UInt32, box: CGRect) -> FrameImage {
    FrameImage(id: id, widthPx: Int(box.width), heightPx: Int(box.height), x: Int(box.minX), y: Int(box.minY))
  }

  // MARK: Input

  var isShowingPage: Bool { geometry != nil && !tooSmall && activePage != nil && !fileMissing }
  private func handle(_ event: InputEvent) {
    switch event {
    case .key(let key): handle(key)
    case .mouse(let mouse): handle(mouse)
    case .graphicsReply(let id, let ok, let message): handleReply(id: id, ok: ok, message: message)
    case .color(let slot, let color):
      themePoll.received(slot, at: monotonicSeconds())
      if let newTheme = themeWatcher.receive(slot, color) { pendingTheme = newTheme }
    // Asked by the next frame, a second after the last query at the soonest.
    case .appearanceChanged: themePoll.request()
    }
  }

  private func handle(_ key: Key) {
    // The diagram viewer takes every key while it is open; most mean nothing there.
    if diagramViewer != nil { return handleDiagramViewerKey(key) }
    var key = key
    if isShowingPage {
      // Find comes first: with its field open, keys are typing, and Escape closes it before it clears a selection.
      if handleFindKey(key) { return }
      switch handleSelectionKey(key) {
      case .notMine: break
      case .done: return
      case .then(let next): key = next
      }
      if let command = zoomCommand(key) { return changeZoom(command) }
    }
    // Shift-Space pages up. Under the keyboard protocol level the viewer asks for, Rex sends it as a plain space, so
    // Shift is read from the system's modifier state, as Cmd is for link clicks.
    if key == .char(" "), NSEvent.modifierFlags.contains(.shift) { key = .pageUp }
    let rowHeight = Double(geometry?.cellHeightPx ?? 0), viewHeight = Double(geometry?.viewHeightPx ?? 0)
    guard let action = keyAction(key, rowHeightPx: rowHeight, viewHeightPx: viewHeight) else { return }
    if action == .quit { terminal.leaveAndExit() }
    guard isShowingPage else { return }
    switch action {
    case .scroll(let px):
      noteRelativeScroll()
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
    noteSwipeGuardPointer(x: mouse.xPx, y: mouse.yPx)
    guard isShowingPage, let page = activePage else { return }
    let t = monotonicSeconds()
    if diagramViewer != nil { return handleDiagramViewerMouse(mouse, at: t) }
    switch mouse.kind {
    case .wheelUp, .wheelDown, .wheelLeft, .wheelRight:
      // A diagram held by the mouse stays where the pointer has it.
      if diagramGrab != nil { return }
      if codeWheelTick(mouse.kind, x: mouse.xPx, y: mouse.yPx, shift: mouse.shift, at: t) { return }
      noteRelativeScroll()
      scroll.wheelTick(direction: mouse.kind == .wheelUp ? -1 : 1, at: t)
    case .press:
      links.press = nil
      // A press stops a block's coast or wheel ease where it is; a stretch still springs back.
      sideways?.motion.stop()
      noteCodePointer(x: mouse.xPx, y: mouse.yPx)
      if pressPath(x: mouse.xPx, y: mouse.yPx) { return }
      if let target = chromeLayout?.mode(atX: mouse.xPx, y: mouse.yPx) {
        switchMode(to: target)
        return
      }
      // The find panel takes its presses whole: no selection starts under it and no link is followed.
      if pressFindPanel(x: mouse.xPx, y: mouse.yPx) { return }
      // So does a code block's copy button.
      if pressCodeCopyButton(x: mouse.xPx, y: mouse.yPx) { return }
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
      case .missed:
        // A click on a drawn diagram, released without a drag, opens it in the diagram viewer.
        beginDiagramPress(x: mouse.xPx, y: mouse.yPx, shift: mouse.shift)
        // A drag from a diagram wider than its column moves it sideways instead of selecting.
        if beginDiagramGrab(x: mouse.xPx, y: mouse.yPx, shift: mouse.shift, at: t) { return }
        selectionPress(x: mouse.xPx, y: mouse.yPx, shift: mouse.shift, at: t)
      }
    case .move:
      noteCodePointer(x: mouse.xPx, y: mouse.yPx)
      if moveDiagramGrab(x: mouse.xPx, y: mouse.yPx, at: t) { return }
      if let offset = drag.offset(
        pointerY: mouse.yPx, scrollbar: scrollbar, thumbLength: thumbLengthPx(of: page), maxOffset: scroll.maxOffset)
      {
        cancelMotion()
        scroll.jump(to: offset, animated: false)
        scrollbar.noteScroll(at: t)
      } else if selectionMove(x: mouse.xPx, y: mouse.yPx) {
        setHoveredLink(nil)
      } else {
        scrollbar.pointerMoved(x: mouse.xPx, y: mouse.yPx, at: t)
        pointerMovedOverBar(x: mouse.xPx, y: mouse.yPx)
        if barPointer.panel == nil { updateLinkHover(x: mouse.xPx, y: mouse.yPx) } else { setHoveredLink(nil) }
        updateCodeCopyHover(x: mouse.xPx, y: mouse.yPx)
      }
    case .release:
      drag.release()
      finishLinkPress(x: mouse.xPx, y: mouse.yPx)
      releaseDiagramGrab(at: t)
      endSelectionDrag()
      finishDiagramPress(x: mouse.xPx, y: mouse.yPx)
    }
  }

  private func handleReply(id: UInt32, ok: Bool, message: String) {
    let chromeIDs = Set(
      [
        bar.imageID, progress.imageID, thumb.imageID, backdrop.imageID, footer.imageID, findPanel.imageID,
        codeCopyButton.imageID, diagramControls.imageID, diagramClose.imageID, diagramViewer?.shown?.id,
        blockSlide?.imageID, blockSlideThumbSlot.imageID,
      ]
      .compactMap { $0 })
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
      let part: ChromePart? =
        bar.forget(imageID: id) ? .bar
        : progress.forget(imageID: id) ? .progress
        : thumb.forget(imageID: id) ? .thumb : backdrop.forget(imageID: id) ? .backdrop
        : footer.forget(imageID: id) ? .footer : findPanel.forget(imageID: id) ? .findPanel
        : codeCopyButton.forget(imageID: id) ? .codeCopy : diagramControls.forget(imageID: id) ? .diagramControls
        : diagramClose.forget(imageID: id) ? .diagramClose : diagramPictureLost(id) ? .diagramPicture
        : blockSlideThumbSlot.forget(imageID: id) ? .blockSlideThumb : blockSlideLost(id) ? .blockSlide : nil
      if let part { chromeLost(part, at: monotonicSeconds(), reason: "keeps being lost (\(message))") }
      lastFrame = nil
    case .unknownGone: lastFrame = nil
    }
  }

  private func receive(_ event: NativeScrollEvent) {
    let t = monotonicSeconds()
    noteSwipeGesture(event, at: t)
    // The diagram viewer pans with the trackpad; the page behind it stays put.
    if diagramViewer != nil {
      receiveDiagramViewerNative(event, at: t)
      return frameNow()
    }
    // A sideways gesture over a wide code block scrolls it; the rest, even 0, goes to the scroll model with the phases.
    let inputBefore = inputSinceLastTick
    inputSinceLastTick = false
    let vertical = receiveNative(event, at: t)
    let before = scroll.offset, wasAnimating = scroll.isAnimating
    scroll.nativeScroll(deltaPx: vertical, phase: event.phase, momentum: event.momentum, at: t)
    // A gesture that moved this page is scroll input.
    if scroll.offset != before { noteRelativeScroll() }
    // A gesture elsewhere on the system changes nothing here and runs no frame.
    let isInput = inputSinceLastTick
    inputSinceLastTick = isInput || inputBefore
    if isInput { noteInput(at: t) }
    if isInput || scroll.isAnimating != wasAnimating { frameNow() }
  }

  // MARK: Debug state

  private func writeDebugState(at t: Double) {
    guard debugWriter != nil else { return }
    let state = DebugState(
      mode: mode == .preview ? "preview" : "raw", offset: scroll.offset, pageHeightPx: activePage?.heightPx ?? 0,
      widthPx: geometry?.pane.widthPx ?? 0, tiles: cache.count, tooSmall: tooSmall,
      firstPaintMs: firstPaintMs, layoutComplete: activePage?.isLayoutComplete ?? false,
      followingEnd: scheduler.follower.isFollowing, longestFrameGapMs: (longestFrameGap * 1000).rounded(),
      lastEndFollowMs: scheduler.follower.lastDuration.map { ($0 * 1000).rounded() }, replacing: incoming != nil,
      firstPaintAfterSizeMs: firstPaintAfterSizeMs, frameWork: frameWork.summary,
      pane: lastPaneRead.map { "\($0.columns)x\($0.rows) \($0.widthPx)x\($0.heightPx)px" } ?? "",
      waitingFor: waitingFor, diagramRenderers: diagrams.renderersMade, diagramsShownMs: diagramsShownMs,
      diagramColdStart: startTime.map { start in
        diagrams.coldStartMarks.mapValues { (($0 - start) * 1000).rounded() }
      } ?? [:], loopRate: "\(loop.rate)")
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
