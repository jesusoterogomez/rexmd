import AppKit
import CoreGraphics
import CoreText
import RexmdLayout
import RexmdScroll

/// Draws the viewer's chrome as images in the pixel format of tiles: the top bar, the progress strip and the scrollbar
/// thumb. The viewer places them over the page.
public enum ChromeRenderer {
  /// The top bar, `widthPx` wide and one cell tall, on the theme's background, with its bottom `progressHeightPx` rows
  /// in `border`: an edge under the bar, and the track the viewer places the accent progress strip over.
  ///
  /// `path` is drawn in 13 pt medium system font in `muted`, so it recedes behind the page's text. It is shown as given
  /// (pass it through `homeRelativePath` for the `~`) and, when wider than the layout's `pathMaxWidthPx`, shortened by
  /// `displayPath`: middle directories collapsed into `…` first, the file name cut only as the last resort. It is
  /// clipped only at its sides.
  ///
  /// The `[raw | preview]` toggle has a 1 px `border` outline with 6 pt corners around both segments. The segment for
  /// `mode` is filled with `chipBackground` and labelled in `foreground`, the other is unfilled and labelled in
  /// `muted`. Labels are 13 pt, medium for `mode` and regular for the other, centred across their segment; a segment too narrow for its label and a corner
  /// radius on each side shows no label rather than a cut one.
  ///
  /// Text is placed by `baseline(of:in:)`: its line box centred in the rows above the edge (the path) or in its
  /// segment (a label), raised as needed to keep its descenders whole within them.
  ///
  /// The image is premultiplied RGBA; `straightRGBA(_:)` gives the bytes to transmit. `widthPx` and the bar's height
  /// must be positive.
  public static func bar(
    layout: ChromeLayout, widthPx: Int, path: String, mode: ViewMode, theme: Theme, scale: Double, status: String? = nil
  ) -> CGImage {
    precondition(widthPx > 0 && layout.barHeightPx > 0, "a bar has a positive width and height")
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: layout.barHeightPx)
    let rowsAbove = layout.barHeightPx - layout.progressHeightPx
    context.setFillColor(srgb(theme.background.r, theme.background.g, theme.background.b))
    context.fill(CGRect(x: 0, y: 0, width: widthPx, height: rowsAbove))
    context.setFillColor(srgb(theme.border.r, theme.border.g, theme.border.b))
    context.fill(CGRect(x: 0, y: rowsAbove, width: widthPx, height: layout.progressHeightPx))

    // A status note takes the right end of the path's room, and the path is fitted to what is left, so they never
    // overlap.
    let statusLeft = status.flatMap {
      drawStatus($0, layout: layout, theme: theme, scale: scale, rowsAbove: rowsAbove, context: context)
    }
    let pathWidth = statusLeft.map { min(layout.pathMaxWidthPx, Int($0) - Int((8 * scale).rounded()) - layout.pathLeftPx) }
      ?? layout.pathMaxWidthPx
    if pathWidth > 0 {
      let font = systemFont(points: 13, scale: scale)
      let color = srgb(theme.muted.r, theme.muted.g, theme.muted.b)
      let shown = fitted(path, font: font, color: color, maxWidth: CGFloat(pathWidth))
      let box = CGRect(x: layout.pathLeftPx, y: 0, width: pathWidth, height: rowsAbove)
      let clip = CGRect(x: layout.pathLeftPx, y: 0, width: pathWidth, height: layout.barHeightPx)
      draw(shown, at: CGPoint(x: box.minX, y: baseline(of: font, in: box)), clip: clip, context: context)
    }

    let control = layout.rawSegment.union(layout.previewSegment)
    guard control.width > 0, control.height > 0 else { return image(of: context) }
    let radius = min(6 * scale, layout.rawSegment.width / 2, control.height / 2)
    let segments = [(ViewMode.raw, layout.rawSegment, "raw"), (.preview, layout.previewSegment, "preview")]
    for (segmentMode, segment, label) in segments {
      let isActive = segmentMode == mode
      let font = systemFont(points: 13, scale: scale, weight: isActive ? .medium : .regular)
      if isActive {
        context.addPath(CGPath(roundedRect: segment, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setFillColor(srgb(theme.chipBackground.r, theme.chipBackground.g, theme.chipBackground.b))
        context.fillPath()
      }
      let color = isActive ? theme.foreground : theme.muted
      let label = line(label, font: font, color: srgb(color.r, color.g, color.b))
      let labelWidth = width(of: label)
      guard labelWidth + 2 * radius <= segment.width else { continue }
      let origin = CGPoint(x: (segment.midX - labelWidth / 2).rounded(), y: baseline(of: font, in: segment))
      draw(label, at: origin, clip: segment, context: context)
    }
    // Stroked on the pixel grid: a 1 px line half a pixel inside the control's edge.
    let outline = control.insetBy(dx: 0.5, dy: 0.5)
    let r = max(0, radius - 0.5)
    context.addPath(CGPath(roundedRect: outline, cornerWidth: r, cornerHeight: r, transform: nil))
    context.setStrokeColor(srgb(theme.border.r, theme.border.g, theme.border.b))
    context.setLineWidth(1)
    context.strokePath()
    return image(of: context)
  }

  /// A bar's status note (`Copied`): 13 pt medium in `accent`, ending 8 pt left of the toggle and centred in the rows
  /// above the edge as the path is. Returns its left edge, or nil when there is no room for it.
  private static func drawStatus(
    _ status: String, layout: ChromeLayout, theme: Theme, scale: Double, rowsAbove: Int, context: CGContext
  ) -> CGFloat? {
    let font = systemFont(points: 13, scale: scale)
    let label = line(status, font: font, color: srgb(theme.accent.r, theme.accent.g, theme.accent.b))
    let right = layout.rawSegment.minX - (8 * scale).rounded()
    let labelWidth = width(of: label)
    let box = CGRect(x: (right - labelWidth).rounded(), y: 0, width: labelWidth, height: CGFloat(rowsAbove))
    guard box.minX >= CGFloat(layout.pathLeftPx), box.height > 0 else { return nil }
    draw(label, at: CGPoint(x: box.minX, y: baseline(of: font, in: box)), clip: box.insetBy(dx: -1, dy: 0), context: context)
    return box.minX
  }

  /// The bytes of `image` to transmit to the terminal: RGBA, top row first, four bytes per pixel, with straight (not
  /// premultiplied) alpha, as kitty's `f=32` expects. Each colour channel of a partly transparent pixel is divided by
  /// its alpha, with rounding; a fully transparent pixel is left as drawn, which is all zeros in premultiplied form.
  public static func straightRGBA(_ image: CGImage) -> [UInt8] {
    let context = topDownContext(data: nil, widthPx: image.width, heightPx: image.height)
    // Undo the flip, so the image's top row lands first in memory.
    context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(image.height)))
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.clear(rect)
    context.draw(image, in: rect)
    guard let data = context.data else { preconditionFailure("a bitmap context owns its pixels") }
    var bytes = [UInt8](UnsafeRawBufferPointer(start: data, count: image.width * image.height * 4))
    for pixel in stride(from: 0, to: bytes.count, by: 4) {
      let alpha = Int(bytes[pixel + 3])
      guard alpha > 0, alpha < 255 else { continue }
      for channel in pixel..<pixel + 3 {
        bytes[channel] = UInt8(min(255, (Int(bytes[channel]) * 255 + alpha / 2) / alpha))
      }
    }
    return bytes
  }

  /// A strip of solid `accent`, `widthPx` by `heightPx`. The viewer crops it to the progress it shows when placing it
  /// over the bar's bottom edge. The image is premultiplied RGBA; `straightRGBA(_:)` gives the bytes to transmit.
  /// Both sizes must be positive.
  public static func progressStrip(widthPx: Int, heightPx: Int, theme: Theme) -> CGImage {
    precondition(widthPx > 0 && heightPx > 0, "a progress strip has a positive width and height")
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: heightPx)
    context.setFillColor(srgb(theme.accent.r, theme.accent.g, theme.accent.b))
    context.fill(CGRect(x: 0, y: 0, width: widthPx, height: heightPx))
    return image(of: context)
  }

  /// The scrollbar thumb, `ScrollbarModel.thumbWidthPx` (8 pt) wide and `lengthPx` long, fully rounded, on
  /// transparency: `foreground` at 45 % opacity at step 3, 30 % at step 2 and 15 % at step 1. Step 0 gives an image
  /// of the same size that is wholly transparent; steps outside 0...3 are held to that range. The image is
  /// premultiplied RGBA; `straightRGBA(_:)` gives the bytes to transmit. `lengthPx` must be positive.
  public static func thumb(lengthPx: Int, scale: Double, theme: Theme, opacityStep: Int) -> CGImage {
    let widthPx = ScrollbarModel(scale: scale).thumbWidthPx
    precondition(lengthPx > 0 && widthPx > 0, "a thumb has a positive width and length")
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: lengthPx)
    let rect = CGRect(x: 0, y: 0, width: widthPx, height: lengthPx)
    context.clear(rect)
    let alpha = 0.45 * Double(min(max(opacityStep, 0), 3)) / 3
    if alpha > 0 {
      let radius = CGFloat(min(widthPx, lengthPx)) / 2
      context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.setFillColor(srgb(theme.foreground.r, theme.foreground.g, theme.foreground.b, alpha: alpha))
      context.fillPath()
    }
    return image(of: context)
  }

  /// The path `text` shortened by `displayPath` until its line fits `maxWidth`.
  private static func fitted(_ text: String, font: CTFont, color: CGColor, maxWidth: CGFloat) -> CTLine {
    let shown = displayPath(text, home: "", maxWidth: Double(maxWidth)) {
      Double(width(of: line($0, font: font, color: color)))
    }
    return line(shown, font: font, color: color)
  }

  /// The whole-pixel baseline for a line in `font` in `box`: its line box (ascent over descent) centred down `box`,
  /// then raised, when the line box is taller than `box`, until its descent ends within `box`, so descenders are
  /// whole and only the tallest marks (an accent on a capital) can reach past the top.
  private static func baseline(of font: CTFont, in box: CGRect) -> CGFloat {
    let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
    let centred = (box.midY - (ascent + descent) / 2 + ascent).rounded()
    return min(centred, box.maxY - descent.rounded(.up))
  }

  /// Draws `line` with its baseline starting at `origin`, clipped to `clip`.
  private static func draw(_ line: CTLine, at origin: CGPoint, clip: CGRect, context: CGContext) {
    context.saveGState()
    context.clip(to: clip)
    // The context is flipped, so the text matrix flips glyphs back upright.
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    context.textPosition = origin
    CTLineDraw(line, context)
    context.restoreGState()
  }

  private static func line(_ text: String, font: CTFont, color: CGColor) -> CTLine {
    let attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ]
    return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
  }

  private static func width(of line: CTLine) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
  }

  private static func systemFont(points: Double, scale: Double, weight: NSFont.Weight = .medium) -> CTFont {
    NSFont.systemFont(ofSize: points * scale, weight: weight) as CTFont
  }

  private static func srgb(_ r: UInt8, _ g: UInt8, _ b: UInt8, alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: alpha)
  }

  private static func image(of context: CGContext) -> CGImage {
    guard let image = context.makeImage() else { preconditionFailure("a bitmap context always makes an image") }
    return image
  }
}
