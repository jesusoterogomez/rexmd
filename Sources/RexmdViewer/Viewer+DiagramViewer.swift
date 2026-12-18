import AppKit
import RexmdDocument
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal

/// The full-pane diagram viewer while it is open: the diagram shown, where it sits and how far it is zoomed, and the
/// picture of it the terminal holds.
struct DiagramViewerState {
  /// The diagram's Mermaid source, its number among the document's diagrams, how many the document had, and its
  /// natural size in points.
  var source: String
  var ordinal: Int
  var count: Int
  var naturalSize: CGSize
  /// The page's device pixels per point when the viewer opened: 100 % shows the diagram at this scale, as the page did.
  let scale: CGFloat
  var viewport: DiagramViewport
  /// The zoom asked for: the viewport's, or the next one while its picture is being made.
  var wantedZoom: Double
  /// When the zoom or the diagram last changed: Mermaid draws it again once that has rested `settleSeconds`.
  var changedAt = -Double.infinity
  /// The best drawing of the diagram in hand, made by Mermaid at `sharpZoom` in `sharpTheme`. A picture at another zoom
  /// is scaled from it until Mermaid has drawn that zoom. A `sharpZoom` of 0 marks a drawing of the diagram before it was
  /// edited.
  var sharp: CGImage
  var sharpZoom: Double
  var sharpTheme: Theme
  /// The picture the terminal holds: its image id, its zoom, and whether it is Mermaid's own drawing at that zoom, in
  /// the current theme, of the current source.
  var shown: (id: UInt32, zoom: Double, isSharp: Bool)?
  /// The number of the latest picture being made off the main thread, and whether it is still being made; a picture
  /// finished for an earlier number is thrown away.
  var job = 0
  var isMaking = false
  /// The zoom, theme and source Mermaid was last asked to draw, so each is asked once.
  var asked: (zoom: Double, theme: Theme, source: String)?
  /// Carries the viewer's drawing requests: those still queued are dropped once it closes.
  let owner = HighlightOwner()
  /// Where a mouse drag panning the picture was pressed.
  var dragFrom: (x: Int, y: Int)?
  /// The control under the pointer.
  var hover: DiagramViewerTarget?
  /// Whether the pointer is over the page area and on no control: a drag there pans (the open hand shows).
  var overView = false

  /// How long the zoom rests before Mermaid draws the diagram again at it.
  static let settleSeconds = 0.25

  /// Whether `sharp` is Mermaid's own drawing of the current source at `zoom` in `theme`.
  func isSharp(atZoom zoom: Double, theme: Theme) -> Bool { sharpZoom == zoom && sharpTheme == theme }
}

/// A press on a drawn diagram, waiting for the release that makes it a click.
public struct DiagramPress: Equatable, Sendable {
  public var block: Int
  public var x, y: Int

  public init(block: Int, x: Int, y: Int) {
    self.block = block
    self.x = x
    self.y = y
  }
}

/// Whether a release at (`x`, `y`) over diagram block `releasedOn` completes a click on the pressed diagram: the button
/// came up on the same diagram within `slopPx` of where it went down. A drag selects instead, or moves a diagram wider
/// than its column sideways.
public func isDiagramClick(press: DiagramPress?, releaseX x: Int, releaseY y: Int, releasedOn: Int?, slopPx: Int) -> Bool {
  guard let press, let releasedOn, releasedOn == press.block else { return false }
  return abs(x - press.x) <= slopPx && abs(y - press.y) <= slopPx
}

/// What a key does while the diagram viewer is open: only Escape and the zoom keys mean something there, besides the
/// keys that leave (`r` and quitting).
public enum DiagramViewerKey: Equatable, Sendable {
  case close
  case zoomIn, zoomOut, fit
  /// Close the viewer, then switch to the raw page.
  case closeAndToggleMode
  case quit
}

/// The viewer's meaning of `key`; nil for a key that does nothing while it is open, so the page behind never moves.
public func diagramViewerKey(_ key: Key) -> DiagramViewerKey? {
  if key == .escape { return .close }
  switch zoomCommand(key) {
  case .zoomIn: return .zoomIn
  case .zoomOut: return .zoomOut
  case .reset: return .fit
  case nil: break
  }
  switch keyAction(key, rowHeightPx: 0, viewHeightPx: 0) {
  case .toggleMode: return .closeAndToggleMode
  case .quit: return .quit
  default: return nil
  }
}

/// The diagram viewer: a click on a drawn diagram (or its expand button) shows it over the page area, where it pans and
/// zooms; Escape or ✕ goes back to the page, which has not moved.
///
/// The picture is made off the main thread straight into shared memory, at the zoom's size on the page's background,
/// and handed to the terminal once per zoom; panning only moves its placement. A zoom first shows the best drawing in
/// hand scaled to the new size, and once the zoom rests Mermaid draws the diagram at it, so its text is sharp.
extension Viewer {
  // MARK: Opening and closing

  /// Opens the viewer on diagram `block` of `page`, the shown preview page.
  func openDiagramViewer(on page: Page, block: Int) {
    guard diagramViewer == nil, mode == .preview, page === activePage, let geometry,
      let picture = page.diagramPicture(block)
    else { return }
    endSelectionDrag()
    setHoveredLink(nil)
    links.press = nil
    diagramPress = nil
    codeCopy.block = nil
    codeCopy.page = nil
    codeCopy.isOverButton = false
    let viewport = DiagramViewport(
      baseWidthPx: Double(picture.naturalSize.width * picture.scale),
      baseHeightPx: Double(picture.naturalSize.height * picture.scale), viewWidthPx: Double(geometry.pane.widthPx),
      viewHeightPx: Double(geometry.viewHeightPx), rowHeightPx: Double(geometry.cellHeightPx),
      columnStepPx: sidewaysTickPx(cellWidthPx: geometry.cellWidthPx), scale: scale)
    diagramViewer = DiagramViewerState(
      source: picture.source, ordinal: picture.ordinal, count: MermaidDiagram.sources(in: document.blocks).count,
      naturalSize: picture.naturalSize, scale: picture.scale, viewport: viewport, wantedZoom: viewport.zoom,
      sharp: picture.image, sharpZoom: 1, sharpTheme: theme)
    diagramGrab = nil
    // The page stays put behind it: a block's stretch is let go at once.
    sideways = nil
    // The click that opened it was in the page area, where a drag now pans: the open hand.
    barPointer.overPage = false
    diagramViewer?.overView = true
    setPointer(text: false)
    noteCodeInput()
    // The page's own drawing is the 100 % picture.
    makeDiagramPicture(from: picture.image, zoom: viewport.zoom, isSharp: viewport.zoom == 1)
  }

  /// Closes the viewer: its picture goes, and the page shows again where it was.
  func closeDiagramViewer() {
    guard let state = diagramViewer else { return }
    if let id = state.shown?.id { appendPending(Kitty.deleteImage(id: id)) }
    diagramViewer = nil
    setPointer(text: barPointer.overPage)
    noteCodeInput()
  }

  // MARK: Keys and the pointer

  /// A key while the viewer is open.
  func handleDiagramViewerKey(_ key: Key) {
    guard let action = diagramViewerKey(key), let state = diagramViewer else { return }
    switch action {
    case .close: closeDiagramViewer()
    case .zoomIn: zoomDiagramViewer(to: state.viewport.steppedZoom(from: state.wantedZoom, up: true))
    case .zoomOut: zoomDiagramViewer(to: state.viewport.steppedZoom(from: state.wantedZoom, up: false))
    case .fit: zoomDiagramViewer(to: state.viewport.fittingZoom)
    case .closeAndToggleMode:
      closeDiagramViewer()
      switchMode(to: mode == .preview ? .raw : .preview)
    case .quit: terminal.leaveAndExit()
    }
  }

  /// A mouse report while the viewer is open: wheel ticks pan, a press on a control acts, a press elsewhere in the page
  /// area starts a drag that pans; the bar works as ever, and a mode switch closes the viewer first.
  func handleDiagramViewerMouse(_ mouse: MouseEvent, at t: Double) {
    guard diagramViewer != nil, let geometry else { return }
    let x = mouse.xPx, y = mouse.yPx
    // Every report places the pointer over the pane, for trackpad gestures (`receiveDiagramViewerNative`).
    noteCodePointer(x: x, y: y)
    switch mouse.kind {
    case .wheelUp, .wheelDown, .wheelLeft, .wheelRight:
      let horizontal =
        mouse.kind == .wheelLeft || (mouse.shift && mouse.kind == .wheelUp) ? -1
        : mouse.kind == .wheelRight || (mouse.shift && mouse.kind == .wheelDown) ? 1 : 0
      let vertical = mouse.shift ? 0 : mouse.kind == .wheelUp ? -1 : mouse.kind == .wheelDown ? 1 : 0
      diagramViewer?.viewport.wheelTick(horizontal: horizontal, vertical: vertical, at: t)
    case .press:
      if pressPath(x: x, y: y) { return }
      if let target = currentChromeLayout?.mode(atX: x, y: y) {
        closeDiagramViewer()
        switchMode(to: target)
        return
      }
      if let target = diagramViewerLayout?.target(atX: x, y: y) {
        pressDiagramViewerControl(target)
        return
      }
      guard y >= geometry.viewTopPx else { return }
      diagramViewer?.viewport.beginDrag()
      diagramViewer?.dragFrom = (x, y)
      setPointer(text: false)
    case .move:
      if let from = diagramViewer?.dragFrom {
        diagramViewer?.viewport.drag(byX: Double(x - from.x), y: Double(y - from.y))
      } else {
        pointerMovedOverBar(x: x, y: y)
        let hover = diagramViewerLayout?.target(atX: x, y: y)
        diagramViewer?.hover = hover
        diagramViewer?.overView = hover == nil && y >= geometry.viewTopPx
        setPointer(text: false)
      }
    case .release:
      diagramViewer?.viewport.endDrag()
      diagramViewer?.dragFrom = nil
      setPointer(text: false)
    }
  }

  private func pressDiagramViewerControl(_ target: DiagramViewerTarget) {
    guard let state = diagramViewer else { return }
    switch target {
    case .close: closeDiagramViewer()
    case .zoomIn: zoomDiagramViewer(to: state.viewport.steppedZoom(from: state.wantedZoom, up: true))
    case .zoomOut: zoomDiagramViewer(to: state.viewport.steppedZoom(from: state.wantedZoom, up: false))
    case .fit: zoomDiagramViewer(to: state.viewport.fittingZoom)
    case .label: break
    }
  }

  /// A precise trackpad event while the viewer is open: it pans the picture, not the page. While the system pointer is
  /// over the pane the gesture is this pane's from its first event, with no terminal tick to wait for (Rex may take a
  /// sideways swipe for its own gesture and send none); elsewhere a tick still has to claim it.
  func receiveDiagramViewerNative(_ event: NativeScrollEvent, at t: Double) {
    guard diagramViewer != nil else { return }
    let overPane = pointerStillOverPane()
    diagramViewer?.viewport.nativeScroll(
      deltaXPx: event.deltaXPx, deltaYPx: event.deltaPx, phase: event.phase, momentum: event.momentum,
      overPane: overPane, at: t)
  }

  // MARK: Zoom

  /// Zooms to `target`: shows Mermaid's drawing at that zoom when it is kept, else the best drawing in hand scaled to it
  /// until Mermaid has drawn it.
  private func zoomDiagramViewer(to target: Double) {
    guard var state = diagramViewer, target != state.wantedZoom else { return }
    state.wantedZoom = target
    state.changedAt = monotonicSeconds()
    if let drawn = diagrams.picture(source: state.source, theme: theme, scale: state.scale * target),
      drawn.naturalSize == state.naturalSize
    {
      state.sharp = drawn.image
      state.sharpZoom = target
      state.sharpTheme = theme
    }
    diagramViewer = state
    makeDiagramPicture(from: state.sharp, zoom: target, isSharp: state.isSharp(atZoom: target, theme: theme))
  }

  // MARK: Each frame

  /// Once a frame while the viewer is open: follows the page area's size, steps the picture's springs, ends a drag whose
  /// release the terminal did not report, asks Mermaid for a sharp drawing once the zoom rests, and makes the picture
  /// again if the terminal lost it. Closes the viewer when the page is no longer shown in preview.
  func stepDiagramViewer(at t: Double) {
    guard var state = diagramViewer else { return }
    guard isShowingPage, mode == .preview, let geometry else {
      closeDiagramViewer()
      return
    }
    state.viewport.resize(viewWidthPx: Double(geometry.pane.widthPx), viewHeightPx: Double(geometry.viewHeightPx))
    _ = state.viewport.step(to: t)
    let dragDropped = state.dragFrom != nil && NSEvent.pressedMouseButtons & 1 == 0
    if dragDropped {
      state.viewport.endDrag()
      state.dragFrom = nil
    }
    // The pointer left the pane without a report: no control is hovered.
    if state.hover != nil, !pointerStayed(at: NSEvent.mouseLocation, since: barPointer.screenLocation) {
      state.hover = nil
    }
    let needsDrawing = state.shown.map { $0.zoom == state.wantedZoom && !$0.isSharp } ?? false
    let asked = state.asked.map { $0.zoom == state.wantedZoom && $0.theme == theme && $0.source == state.source } ?? false
    if needsDrawing, !asked, t - state.changedAt >= DiagramViewerState.settleSeconds {
      let zoom = state.wantedZoom, theme = theme, source = state.source
      state.asked = (zoom, theme, source)
      diagrams.requestPicture(source: source, theme: theme, scale: state.scale * zoom, owner: state.owner) {
        [weak self] in self?.diagramDrawn(source: source, zoom: zoom, theme: theme)
      }
    }
    diagramViewer = state
    if dragDropped { setPointer(text: false) }
    if state.shown == nil, !state.isMaking, mayMakeChrome(.diagramPicture, at: t) {
      makeDiagramPicture(
        from: state.sharp, zoom: state.wantedZoom, isSharp: state.isSharp(atZoom: state.wantedZoom, theme: theme))
    }
  }

  /// Mermaid has drawn `source` at `zoom` in `theme`: when the viewer still wants it, its picture is made from that.
  private func diagramDrawn(source: String, zoom: Double, theme drawnTheme: Theme) {
    guard var state = diagramViewer, state.source == source, state.wantedZoom == zoom, theme == drawnTheme,
      let drawn = diagrams.picture(source: source, theme: drawnTheme, scale: state.scale * zoom)
    else { return }
    state.sharp = drawn.image
    state.sharpZoom = zoom
    state.sharpTheme = drawnTheme
    diagramViewer = state
    makeDiagramPicture(from: drawn.image, zoom: zoom, isSharp: true, naturalSize: drawn.naturalSize)
  }

  // MARK: The picture

  /// Makes the picture at `zoom` from `bitmap` off the main thread, into shared memory, and hands it to the terminal in
  /// place of the shown one; the viewport takes the zoom (and `naturalSize`, for a diagram whose size changed) as it is
  /// shown. A zoom past what a diagram of that size allows is held to it, and drawn sharp later.
  private func makeDiagramPicture(from bitmap: CGImage, zoom: Double, isSharp: Bool, naturalSize: CGSize? = nil) {
    guard var state = diagramViewer else { return }
    let natural = naturalSize ?? state.naturalSize
    let viewport = natural == state.naturalSize ? state.viewport : resized(state.viewport, to: natural, scale: state.scale)
    let held = min(max(zoom, viewport.minimumZoom), viewport.maximumZoom)
    let size = viewport.imageSize(atZoom: held)
    state.job += 1
    state.isMaking = true
    if held != zoom { state.wantedZoom = held }
    let job = state.job, sharp = isSharp && held == zoom
    diagramViewer = state
    let terminal = terminal, background = theme.background, picture = DiagramBitmap(image: bitmap)
    // The owner tells this opening of the viewer from a later one, whose job numbers start again.
    let opening = DiagramOpening(owner: state.owner)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let name = terminal.share(widthPx: size.widthPx, heightPx: size.heightPx, at: monotonicSeconds()) { memory in
        ChromeRenderer.diagramPicture(
          picture.image, widthPx: size.widthPx, heightPx: size.heightPx, background: background, into: memory)
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self else {
            if let name { unlinkSharedTile(name) }
            return
          }
          self.diagramPictureMade(
            name, opening: opening, job: job, zoom: held, size: size, isSharp: sharp, naturalSize: natural,
            viewport: viewport)
        }
      }
    }
  }

  private func diagramPictureMade(
    _ name: String?, opening: DiagramOpening, job: Int, zoom: Double, size: (widthPx: Int, heightPx: Int),
    isSharp: Bool, naturalSize: CGSize, viewport: DiagramViewport
  ) {
    guard var state = diagramViewer, state.owner === opening.owner, job == state.job else {
      // A later picture is on its way, or the viewer closed: the terminal never reads this one.
      if let name { unlinkSharedTile(name) }
      return
    }
    state.isMaking = false
    guard let name else {
      diagramViewer = state
      chromeLost(.diagramPicture, at: monotonicSeconds(), reason: "cannot be made")
      return
    }
    let id = newImageID()
    appendPending(Kitty.transmitShared(id: id, width: size.widthPx, height: size.heightPx, shmName: name))
    if let old = state.shown?.id { appendPending(Kitty.deleteImage(id: old)) }
    if naturalSize != state.naturalSize {
      state.naturalSize = naturalSize
      state.viewport = viewport
    }
    if zoom != state.viewport.zoom { state.viewport.setZoom(zoom) }
    state.shown = (id, zoom, isSharp)
    diagramViewer = state
  }

  /// A viewport for a diagram of `natural` points at `scale`, in `old`'s view.
  private func resized(_ old: DiagramViewport, to natural: CGSize, scale pixelsPerPoint: CGFloat) -> DiagramViewport {
    guard let geometry else { return old }
    return DiagramViewport(
      baseWidthPx: Double(natural.width * pixelsPerPoint), baseHeightPx: Double(natural.height * pixelsPerPoint),
      viewWidthPx: old.viewWidthPx, viewHeightPx: old.viewHeightPx, rowHeightPx: Double(geometry.cellHeightPx),
      columnStepPx: sidewaysTickPx(cellWidthPx: geometry.cellWidthPx), scale: scale)
  }

  /// The terminal lost image `id`: when it was the picture, it is made again by the next frame. Returns whether it was.
  func diagramPictureLost(_ id: UInt32) -> Bool {
    guard diagramViewer?.shown?.id == id else { return false }
    diagramViewer?.shown = nil
    return true
  }

  // MARK: New text or theme

  /// The pages are about to show `newDocument` in `newTheme`. The viewer stays on its diagram: the same source wherever
  /// it now is (the one nearest its old place when there are several), or, with as many diagrams as before, the edited
  /// diagram in its place, drawn again. When neither is there it closes. A new theme draws it again too.
  func followDiagramViewer(to newDocument: Document, theme newTheme: Theme) {
    guard var state = diagramViewer else { return }
    if newDocument.source != document.source {
      let sources = MermaidDiagram.sources(in: newDocument.blocks)
      if let nearest = sources.indices.filter({ sources[$0] == state.source })
        .min(by: { abs($0 - state.ordinal) < abs($1 - state.ordinal) })
      {
        state.ordinal = nearest
      } else if sources.count == state.count, sources.indices.contains(state.ordinal) {
        state.source = sources[state.ordinal]
        state.changedAt = -Double.infinity
        state.shown?.isSharp = false
        state.sharpZoom = 0
      } else {
        closeDiagramViewer()
        return
      }
      state.count = sources.count
    }
    if newTheme != theme {
      state.changedAt = -Double.infinity
      state.shown?.isSharp = false
    }
    diagramViewer = state
  }

  // MARK: The frame

  /// Where the viewer's controls go in the pane; nil while it is closed or the pane has no room for them.
  var diagramViewerLayout: DiagramViewerLayout? {
    guard diagramViewer != nil, let geometry else { return nil }
    return DiagramViewerLayout(
      paneWidthPx: geometry.pane.widthPx, paneHeightPx: geometry.pane.rows * geometry.cellHeightPx,
      viewTopPx: geometry.viewTopPx, scale: scale)
  }

  /// The shown part of the picture and where it goes; nil while the viewer is closed or has no picture yet.
  func diagramViewerFrameImage() -> FrameImage? {
    guard let state = diagramViewer, let shown = state.shown, let geometry,
      let placement = state.viewport.placement(viewLeftPx: 0, viewTopPx: geometry.viewTopPx)
    else { return nil }
    return FrameImage(
      id: shown.id, sourceX: placement.sourceX, sourceY: placement.sourceY, widthPx: placement.widthPx,
      heightPx: placement.heightPx, x: placement.paneX, y: placement.paneY)
  }

  /// What the zoom pill shows: the zoom asked for, so a step shows at once.
  func diagramControlsSpec(layout: DiagramViewerLayout?) -> DiagramControlsSpec? {
    guard let state = diagramViewer, let layout else { return nil }
    let hover = state.hover.flatMap { $0.isButton && $0 != .close ? $0 : nil }
    return DiagramControlsSpec(
      layout: layout, zoomLabel: zoomLabel(state.wantedZoom), hover: hover, theme: theme, scale: scale)
  }

  func diagramCloseSpec(layout: DiagramViewerLayout?) -> DiagramCloseSpec? {
    guard let state = diagramViewer, let layout else { return nil }
    return DiagramCloseSpec(layout: layout, isHovered: state.hover == .close, theme: theme, scale: scale)
  }

  // MARK: Clicking a diagram on the page

  /// A single click's press on the page: remembers a drawn diagram under it, whose release (without a drag) opens it.
  func beginDiagramPress(x: Int, y: Int, shift: Bool) {
    diagramPress = nil
    guard !shift, mode == .preview, let page = activePage, let point = pagePoint(x: x, y: y),
      let block = page.diagramBlock(atX: point.x, y: point.y)
    else { return }
    diagramPress = DiagramPress(block: block, x: x, y: y)
  }

  /// The button came up at (`x`, `y`): opens the diagram pressed when this is a click on it.
  func finishDiagramPress(x: Int, y: Int) {
    guard let press = diagramPress else { return }
    diagramPress = nil
    guard let page = activePage else { return }
    let releasedOn = pagePoint(x: x, y: y).flatMap { page.diagramBlock(atX: $0.x, y: $0.y) }
    let slop = clickSlopPx
    guard isDiagramClick(press: press, releaseX: x, releaseY: y, releasedOn: releasedOn, slopPx: slop) else { return }
    openDiagramViewer(on: page, block: press.block)
  }
}

/// A drawn diagram's bitmap, which is immutable, handed to the queue that makes the viewer's picture.
private struct DiagramBitmap: @unchecked Sendable {
  let image: CGImage
}

/// One opening of the viewer, by its owner, held weakly so a picture made for it does not keep it.
private struct DiagramOpening: Sendable {
  weak var owner: HighlightOwner?
}
