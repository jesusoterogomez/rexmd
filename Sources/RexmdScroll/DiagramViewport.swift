import CoreGraphics

/// Where a diagram shown in the full-pane diagram viewer sits, and how far it is zoomed: pure, so it is tested without a
/// terminal.
///
/// The view is the page area, `viewWidthPx` by `viewHeightPx`. The picture at zoom 1 is `baseWidthPx` by
/// `baseHeightPx`, the diagram's natural size at the page's scale, so 100 % shows it as the page does. Along each axis
/// the picture sits on a canvas `marginPx` larger on both sides: when the canvas fits the view the picture is centred
/// and stays there; when it does not, it starts at the canvas's top-left (the picture `marginPx` in from the view's
/// edges) and pans, held to the canvas, so the picture can never be lost off an edge.
///
/// Each axis is a `ScrollModel`, the page's own, so a trackpad pans it 1:1 with the system's momentum and a rubber band
/// at the canvas's edges. A gesture made with the system pointer over the pane pans from its first event; otherwise a
/// terminal wheel tick claims it for this pane as it does for the page. A plain wheel tick moves it a step through the
/// spring. A mouse drag moves it with the pointer, held to the canvas.
///
/// Zoom runs from 25 % to 400 %, and further held so the picture stays within `maximumSidePx` a side and
/// `maximumPixels` in all, the largest image sent to the terminal; a step keeps the point at the view's centre where
/// it is.
public struct DiagramViewport: Sendable {
  /// The zoom steps, as `zoomIn` and `zoomOut` go through them.
  public static let zoomLevels: [Double] = [0.25, 0.33, 0.5, 0.67, 0.8, 1, 1.25, 1.5, 2, 2.5, 3, 4]
  /// The largest side and the most pixels the picture may have at any zoom.
  public static let maximumSidePx = 10_000.0
  public static let maximumPixels = 16_000_000.0
  /// The canvas's margin around the picture, in points.
  public static let marginPoints = 24.0

  /// The picture's size at zoom 1, in device pixels.
  public let baseWidthPx, baseHeightPx: Double
  public private(set) var viewWidthPx, viewHeightPx: Double
  public private(set) var zoom: Double
  private let marginPx: Double
  private var x = ScrollModel(), y = ScrollModel()
  /// The latest trackpad event's time: a terminal wheel tick soon after it claims the gesture rather than moving.
  private var lastNative = -Double.infinity
  /// Both axes' offsets when a mouse drag started.
  private var dragStart: (x: Double, y: Double)?

  /// A viewport for a picture of `baseWidthPx` by `baseHeightPx` at zoom 1, in a view of `viewWidthPx` by
  /// `viewHeightPx`, at 100 % (or the largest zoom allowed, if smaller). A wheel tick moves `rowHeightPx` up or down and
  /// `columnStepPx` sideways; `scale` is the display's pixels per point.
  public init(
    baseWidthPx: Double, baseHeightPx: Double, viewWidthPx: Double, viewHeightPx: Double, rowHeightPx: Double,
    columnStepPx: Double, scale: Double
  ) {
    self.baseWidthPx = max(1, baseWidthPx.isFinite ? baseWidthPx : 1)
    self.baseHeightPx = max(1, baseHeightPx.isFinite ? baseHeightPx : 1)
    self.viewWidthPx = max(0, viewWidthPx)
    self.viewHeightPx = max(0, viewHeightPx)
    marginPx = (Self.marginPoints * max(scale, 0)).rounded()
    zoom = 1
    x.rowHeight = columnStepPx
    y.rowHeight = rowHeightPx
    zoom = min(1, maximumZoom)
    syncBounds()
  }

  // MARK: Size and place

  /// The largest zoom: 400 %, or less where the picture would pass `maximumSidePx` or `maximumPixels`.
  public var maximumZoom: Double {
    min(
      Self.zoomLevels.last!, Self.maximumSidePx / baseWidthPx, Self.maximumSidePx / baseHeightPx,
      (Self.maximumPixels / (baseWidthPx * baseHeightPx)).squareRoot())
  }

  /// The smallest zoom: 25 %, or the largest zoom when that is smaller.
  public var minimumZoom: Double { min(Self.zoomLevels.first!, maximumZoom) }

  /// The picture's size at `zoom`, in whole device pixels.
  public func imageSize(atZoom zoom: Double) -> (widthPx: Int, heightPx: Int) {
    (max(1, Int((baseWidthPx * zoom).rounded())), max(1, Int((baseHeightPx * zoom).rounded())))
  }

  /// The picture's size at the current zoom.
  public var imageSize: (widthPx: Int, heightPx: Int) { imageSize(atZoom: zoom) }

  /// The picture's top-left corner in the view, in device pixels, stretched past an edge while a gesture pulls it.
  public var origin: (x: Double, y: Double) {
    let size = imageSize
    return (base(length: Double(size.widthPx), view: viewWidthPx) - x.offset,
      base(length: Double(size.heightPx), view: viewHeightPx) - y.offset)
  }

  /// Whether a spring or a rubber band is moving the picture, so `step(to:)` has work to do.
  public var isAnimating: Bool { x.isAnimating || y.isAnimating }

  /// A new view size, as when the pane is resized; the picture is held to its canvas in the new view.
  public mutating func resize(viewWidthPx: Double, viewHeightPx: Double) {
    guard viewWidthPx != self.viewWidthPx || viewHeightPx != self.viewHeightPx else { return }
    self.viewWidthPx = max(0, viewWidthPx)
    self.viewHeightPx = max(0, viewHeightPx)
    syncBounds()
  }

  /// Where the picture's left or top edge sits with the axis at offset 0: centred when its canvas fits the view, else
  /// the margin in from the view's edge.
  private func base(length: Double, view: Double) -> Double {
    length + 2 * marginPx <= view ? ((view - length) / 2).rounded() : marginPx
  }

  /// Each axis's range and rubber band from the canvas and the view.
  private mutating func syncBounds() {
    let size = imageSize
    x.viewHeight = viewWidthPx
    y.viewHeight = viewHeightPx
    x.maxOffset = max(0, Double(size.widthPx) + 2 * marginPx - viewWidthPx)
    y.maxOffset = max(0, Double(size.heightPx) + 2 * marginPx - viewHeightPx)
  }

  // MARK: Zoom

  /// The zoom one step in (`up`) or out from the current one (from the nearest step, for a zoom between them), held to
  /// `minimumZoom...maximumZoom`.
  public func steppedZoom(from zoom: Double, up: Bool) -> Double {
    let next =
      up
      ? Self.zoomLevels.first { $0 > zoom + 0.001 } ?? Self.zoomLevels.last!
      : Self.zoomLevels.last { $0 < zoom - 0.001 } ?? Self.zoomLevels.first!
    return min(max(next, minimumZoom), maximumZoom)
  }

  /// The zoom that shows the whole picture with its margins in the view, but never above 100 %, held to
  /// `minimumZoom...maximumZoom`.
  public var fittingZoom: Double {
    let width = (viewWidthPx - 2 * marginPx) / baseWidthPx, height = (viewHeightPx - 2 * marginPx) / baseHeightPx
    let fit = max(0, min(width, height, 1))
    return min(max(fit, minimumZoom), maximumZoom)
  }

  /// Zooms to `newZoom`, held to `minimumZoom...maximumZoom`, keeping the picture's point at the view's centre there,
  /// as far as the canvas allows. Ends any motion.
  public mutating func setZoom(_ newZoom: Double) {
    let target = min(max(newZoom.isFinite ? newZoom : zoom, minimumZoom), maximumZoom)
    let before = imageSize, place = origin
    let centre = (x: viewWidthPx / 2, y: viewHeightPx / 2)
    // The share of the picture at the centre, along each axis.
    let shareX = (centre.x - place.x) / Double(before.widthPx), shareY = (centre.y - place.y) / Double(before.heightPx)
    zoom = target
    syncBounds()
    let after = imageSize
    let originX = centre.x - shareX * Double(after.widthPx), originY = centre.y - shareY * Double(after.heightPx)
    x.jump(to: base(length: Double(after.widthPx), view: viewWidthPx) - originX, animated: false)
    y.jump(to: base(length: Double(after.heightPx), view: viewHeightPx) - originY, animated: false)
    dragStart = nil
  }

  // MARK: Panning

  /// A precise trackpad event, as `NativeScrollEvent` gives it: `deltaXPx` positive shows more of the right side,
  /// `deltaYPx` positive more of the bottom. With `overPane` (the system pointer is over this pane) it pans at once,
  /// with no terminal tick needed to claim the gesture: Rex may send none for a sideways swipe.
  public mutating func nativeScroll(
    deltaXPx: Double, deltaYPx: Double, phase: GesturePhase, momentum: GesturePhase, overPane: Bool = false,
    at t: Double
  ) {
    if t.isFinite { lastNative = max(lastNative, t) }
    x.nativeScroll(deltaPx: deltaXPx, phase: phase, momentum: momentum, overPane: overPane, at: t)
    y.nativeScroll(deltaPx: deltaYPx, phase: phase, momentum: momentum, overPane: overPane, at: t)
  }

  /// A terminal wheel tick: `horizontal` is +1 right and -1 left, `vertical` +1 down and -1 up. Within 0.15 s of a
  /// trackpad event it only claims the gesture for this pane, on both axes; otherwise it moves a step.
  public mutating func wheelTick(horizontal: Int, vertical: Int, at t: Double) {
    guard horizontal != 0 || vertical != 0 else { return }
    if t.isFinite, t - lastNative < SidewaysGesture.claimWindow {
      x.wheelTick(direction: 1, at: t)
      y.wheelTick(direction: 1, at: t)
      return
    }
    if horizontal != 0 { x.wheelTick(direction: horizontal, at: t) }
    if vertical != 0 { y.wheelTick(direction: vertical, at: t) }
  }

  /// A mouse press that starts dragging the picture.
  public mutating func beginDrag() {
    x.jump(to: x.clampedOffset, animated: false)
    y.jump(to: y.clampedOffset, animated: false)
    dragStart = (x.clampedOffset, y.clampedOffset)
  }

  /// The pointer has moved `dx`, `dy` device pixels since the drag began: the picture moves with it, held to its canvas.
  public mutating func drag(byX dx: Double, y dy: Double) {
    guard let start = dragStart, dx.isFinite, dy.isFinite else { return }
    x.jump(to: start.x - dx, animated: false)
    y.jump(to: start.y - dy, animated: false)
  }

  public mutating func endDrag() { dragStart = nil }

  /// Whether a mouse drag is under way.
  public var isDragging: Bool { dragStart != nil }

  /// Advances springs and rubber bands to time `t`. Returns true while anything is still moving.
  public mutating func step(to t: Double) -> Bool {
    let movingX = x.step(to: t), movingY = y.step(to: t)
    return movingX || movingY
  }

  // MARK: Placing

  /// The part of the picture that shows and where it goes, for a view whose top-left corner is at pane position
  /// (`viewLeftPx`, `viewTopPx`): the source rect in the picture and the pane position of its top-left corner, in whole
  /// pixels. Nil when none of it shows.
  public func placement(viewLeftPx: Int, viewTopPx: Int) -> DiagramPlacement? {
    let size = imageSize, place = origin
    let originX = Int(place.x.rounded()), originY = Int(place.y.rounded())
    let left = max(0, originX), right = min(Int(viewWidthPx), originX + size.widthPx)
    let top = max(0, originY), bottom = min(Int(viewHeightPx), originY + size.heightPx)
    guard right > left, bottom > top else { return nil }
    return DiagramPlacement(
      sourceX: left - originX, sourceY: top - originY, widthPx: right - left, heightPx: bottom - top,
      paneX: viewLeftPx + left, paneY: viewTopPx + top)
  }
}

/// The shown part of the diagram viewer's picture: a source rect in the picture, and the pane position its top-left
/// corner goes to.
public struct DiagramPlacement: Equatable, Sendable {
  public var sourceX, sourceY, widthPx, heightPx: Int
  public var paneX, paneY: Int

  public init(sourceX: Int, sourceY: Int, widthPx: Int, heightPx: Int, paneX: Int, paneY: Int) {
    self.sourceX = sourceX
    self.sourceY = sourceY
    self.widthPx = widthPx
    self.heightPx = heightPx
    self.paneX = paneX
    self.paneY = paneY
  }
}
