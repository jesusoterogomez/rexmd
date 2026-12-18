import AppKit
import CoreGraphics
import CoreText
import RexmdLayout
import RexmdScroll
import RexmdTerminal

/// The diagram viewer's controls and a diagram's expand icon.
extension ChromeRenderer {
  /// The diagram viewer's zoom pill, an image of `layout.pill`'s size on transparency, in the find panel's style: a
  /// rounded box (the page's `background`, a 1 px `border` outline, 10 pt corners) holding the `−` button, `zoomLabel`
  /// in 12 pt medium `muted` centred in its room, the `+` button, a divider in `border`, and the fit button (four corner
  /// marks). Icons are thin strokes in `muted`; the `hover`ed button has a brighter icon and a faint rounded fill behind
  /// it, as the find panel's do. The image is premultiplied RGBA; `straightRGBA(_:)` gives the bytes to transmit.
  public static func diagramControls(
    layout: DiagramViewerLayout, zoomLabel: String, hover: DiagramViewerTarget?, theme: Theme, scale: Double
  ) -> CGImage {
    let box = layout.pill
    let context = panelContext(box: box, theme: theme, scale: scale)
    let font = systemFont(points: 12, scale: scale)
    let text = line(zoomLabel, font: font, color: srgb(theme.muted.r, theme.muted.g, theme.muted.b))
    let origin = CGPoint(x: (layout.label.midX - width(of: text) / 2).rounded(), y: baseline(of: font, in: layout.label))
    draw(text, at: origin, clip: layout.label, context: context)
    let dividerHeight = (box.height * 0.5).rounded()
    context.setFillColor(srgb(theme.border.r, theme.border.g, theme.border.b))
    context.fill(
      CGRect(
        x: layout.dividerX, y: (box.midY - dividerHeight / 2).rounded(), width: max(1, scale.rounded() / 2),
        height: dividerHeight))
    let buttons: [(DiagramViewerTarget, CGRect)] = [
      (.zoomOut, layout.zoomOutButton), (.zoomIn, layout.zoomInButton), (.fit, layout.fitButton),
    ]
    for (target, button) in buttons {
      drawViewerButton(target, in: button, panel: box, isHovered: hover == target, theme: theme, scale: scale, context: context)
    }
    return image(of: context)
  }

  /// The diagram viewer's close button, an image of `layout.closeButton`'s size: a rounded box like the zoom pill's
  /// holding an x, brighter with a faint fill behind it while `isHovered`.
  public static func diagramCloseButton(layout: DiagramViewerLayout, isHovered: Bool, theme: Theme, scale: Double) -> CGImage {
    let box = layout.closeButton
    let context = panelContext(box: box, theme: theme, scale: scale)
    drawViewerButton(.close, in: box, panel: box, isHovered: isHovered, theme: theme, scale: scale, context: context)
    return image(of: context)
  }

  /// A context of `box`'s size, drawn in pane coordinates, holding the panel's rounded fill and outline.
  private static func panelContext(box: CGRect, theme: Theme, scale: Double) -> CGContext {
    let context = topDownContext(data: nil, widthPx: max(1, Int(box.width)), heightPx: max(1, Int(box.height)))
    context.translateBy(x: -box.minX, y: -box.minY)
    context.clear(box)
    let radius = min(10 * scale, box.height / 2)
    context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.setFillColor(srgb(theme.background.r, theme.background.g, theme.background.b))
    context.fillPath()
    let outline = box.insetBy(dx: 0.5, dy: 0.5)
    let outlineRadius = max(0, radius - 0.5)
    context.addPath(CGPath(roundedRect: outline, cornerWidth: outlineRadius, cornerHeight: outlineRadius, transform: nil))
    context.setStrokeColor(srgb(theme.border.r, theme.border.g, theme.border.b))
    context.setLineWidth(1)
    context.strokePath()
    return context
  }

  /// One of the viewer's buttons, its icon centred in `button` across `panel`'s height.
  private static func drawViewerButton(
    _ target: DiagramViewerTarget, in button: CGRect, panel: CGRect, isHovered: Bool, theme: Theme, scale: Double,
    context: CGContext
  ) {
    let tint = isHovered ? mix(theme.muted, theme.foreground, 0.7) : theme.muted
    let center = CGPoint(x: button.midX, y: panel.midY)
    if isHovered {
      let size = min(button.width, panel.height) - (4 * scale).rounded()
      let wash = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
      context.addPath(CGPath(roundedRect: wash, cornerWidth: 6 * scale, cornerHeight: 6 * scale, transform: nil))
      context.setFillColor(srgb(theme.foreground.r, theme.foreground.g, theme.foreground.b, alpha: 0.1))
      context.fillPath()
    }
    let path = CGMutablePath()
    switch target {
    case .zoomOut, .zoomIn:
      let half = 5 * scale
      path.move(to: CGPoint(x: center.x - half, y: center.y))
      path.addLine(to: CGPoint(x: center.x + half, y: center.y))
      if target == .zoomIn {
        path.move(to: CGPoint(x: center.x, y: center.y - half))
        path.addLine(to: CGPoint(x: center.x, y: center.y + half))
      }
    case .fit:
      // A corner mark at each corner of a square, pointing out.
      let half = 5.5 * scale, arm = 3 * scale
      for (dx, dy) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)] {
        let corner = CGPoint(x: center.x + dx * half, y: center.y + dy * half)
        path.move(to: CGPoint(x: corner.x, y: corner.y - dy * arm))
        path.addLine(to: corner)
        path.addLine(to: CGPoint(x: corner.x - dx * arm, y: corner.y))
      }
    case .close:
      let half = 4.5 * scale
      path.move(to: CGPoint(x: center.x - half, y: center.y - half))
      path.addLine(to: CGPoint(x: center.x + half, y: center.y + half))
      path.move(to: CGPoint(x: center.x + half, y: center.y - half))
      path.addLine(to: CGPoint(x: center.x - half, y: center.y + half))
    case .label:
      return
    }
    stroke(path, color: srgb(tint.r, tint.g, tint.b), scale: scale, context: context)
  }

  /// Draws the diagram viewer's picture into `memory`, `widthPx` by `heightPx` pixels in the format kitty's `f=32` takes:
  /// `background` all over, then `diagram` scaled to the whole of it with high-quality interpolation (a copy when it is
  /// that size already). Every pixel is opaque, so it needs no conversion to straight alpha. Safe on any thread.
  public static func diagramPicture(
    _ diagram: CGImage, widthPx: Int, heightPx: Int, background: RGB, into memory: UnsafeMutableRawPointer
  ) {
    guard
      let context = CGContext(
        data: memory, width: widthPx, height: heightPx, bitsPerComponent: 8, bytesPerRow: widthPx * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    // Unflipped: an image drawn into the whole rect lands upright, its top row first in memory.
    let rect = CGRect(x: 0, y: 0, width: widthPx, height: heightPx)
    context.setFillColor(srgb(background.r, background.g, background.b))
    context.fill(rect)
    context.interpolationQuality = diagram.width == widthPx && diagram.height == heightPx ? .none : .high
    context.draw(diagram, in: rect)
  }

  /// The expand icon about `center`: two diagonal arrows pointing out, to the top right and the bottom left.
  static func drawExpandIcon(center: CGPoint, color: CGColor, scale: Double, context: CGContext) {
    let path = CGMutablePath()
    let reach = 5 * scale, start = 1.5 * scale, head = 3.2 * scale
    for direction in [1.0, -1.0] {
      // Up and right for 1 (y grows downward), down and left for -1.
      let tip = CGPoint(x: center.x + direction * reach, y: center.y - direction * reach)
      path.move(to: CGPoint(x: center.x + direction * start, y: center.y - direction * start))
      path.addLine(to: tip)
      path.move(to: CGPoint(x: tip.x - direction * head, y: tip.y))
      path.addLine(to: tip)
      path.addLine(to: CGPoint(x: tip.x, y: tip.y + direction * head))
    }
    stroke(path, color: color, scale: scale, context: context)
  }

  /// Strokes `path` round-capped, about 1.4 pt thick.
  private static func stroke(_ path: CGPath, color: CGColor, scale: Double, context: CGContext) {
    context.addPath(path)
    context.setStrokeColor(color)
    context.setLineWidth(max(1, 1.4 * scale))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()
  }
}

extension ChromeRenderer {
  /// Composes `slide` into `memory`, `slide.widthPx + 2 * marginPx` by `slide.heightPx` pixels, four bytes a pixel, red
  /// first, top row first, opaque: each row's background across the whole width, then the picture over it, `marginPx`
  /// in from the left, pixel for pixel, as the page's tiles draw it. The margins are where the diagram shows while
  /// stretched past an end.
  public static func diagramSlide(_ slide: DiagramSlideSource, marginPx: Int = 0, into memory: UnsafeMutableRawPointer) {
    let margin = max(0, marginPx)
    let width = slide.widthPx + 2 * margin, height = slide.heightPx
    guard
      let context = CGContext(
        data: memory, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    // Unflipped: an image drawn into the whole rect lands upright, its top row first in memory.
    context.interpolationQuality = .none
    context.draw(slide.background, in: CGRect(x: 0, y: 0, width: width, height: height))
    context.draw(slide.picture, in: CGRect(x: margin, y: 0, width: slide.widthPx, height: height))
  }
}
