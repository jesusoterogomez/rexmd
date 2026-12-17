import AppKit
import CoreGraphics
import CoreText
import RexmdLayout
import RexmdScroll

/// Draws the viewer's chrome as images in the pixel format of tiles: the top bar, the progress strip and the scrollbar
/// thumb. The viewer places them over the page.
public enum ChromeRenderer {
  /// The top bar, `widthPx` wide and one cell tall, on the theme's background: `path` in 13 pt medium system font in
  /// `foreground`, and the `[raw | preview]` toggle with the segment for `mode` filled in `border` and labelled in
  /// `foreground`, the other labelled in `muted`. Labels are 10 pt medium, so they fit a segment only a little shorter
  /// than a cell with room around them.
  ///
  /// `path` is shown as given (pass it through `displayPath` for the `~`) and, when wider than the layout's
  /// `pathMaxWidthPx`, cut from the left after a leading `…` to the most characters that fit. The bottom
  /// `progressHeightPx` rows are left as background for the progress strip. The path is centred by its capital
  /// letters' height in the rows above the strip; the labels, all lowercase, by the mean of their x-height and cap
  /// height in their segments, which leaves equal room above the dot of the `i` and below the descender of the `p` of
  /// `preview`. Baselines are on whole pixels. `widthPx` and the bar's height must be positive.
  public static func bar(
    layout: ChromeLayout, widthPx: Int, path: String, mode: ViewMode, theme: Theme, scale: Double
  ) -> CGImage {
    precondition(widthPx > 0 && layout.barHeightPx > 0, "a bar has a positive width and height")
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: layout.barHeightPx)
    context.setFillColor(srgb(theme.background.r, theme.background.g, theme.background.b))
    context.fill(CGRect(x: 0, y: 0, width: widthPx, height: layout.barHeightPx))

    if layout.pathMaxWidthPx > 0 {
      let font = systemFont(points: 13, scale: scale)
      let color = srgb(theme.foreground.r, theme.foreground.g, theme.foreground.b)
      let shown = fitted(path, font: font, color: color, maxWidth: CGFloat(layout.pathMaxWidthPx))
      let box = CGRect(
        x: layout.pathLeftPx, y: 0, width: layout.pathMaxWidthPx, height: layout.barHeightPx - layout.progressHeightPx)
      draw(shown, in: box, centredAcross: false, centredHeight: CTFontGetCapHeight(font), context: context)
    }

    let font = systemFont(points: 10, scale: scale)
    // Between the x-height, where most of a lowercase label is, and the cap height, which the dot of the `i` reaches.
    let labelHeight = (CTFontGetXHeight(font) + CTFontGetCapHeight(font)) / 2
    let active = srgb(theme.foreground.r, theme.foreground.g, theme.foreground.b)
    let inactive = srgb(theme.muted.r, theme.muted.g, theme.muted.b)
    let segments = [(ViewMode.raw, layout.rawSegment, "raw"), (.preview, layout.previewSegment, "preview")]
    for (segmentMode, segment, label) in segments where segment.width > 0 && segment.height > 0 {
      let isActive = segmentMode == mode
      if isActive {
        let radius = min(4 * scale, segment.width / 2, segment.height / 2)
        context.addPath(CGPath(roundedRect: segment, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setFillColor(srgb(theme.border.r, theme.border.g, theme.border.b))
        context.fillPath()
      }
      let label = line(label, font: font, color: isActive ? active : inactive)
      draw(label, in: segment, centredAcross: true, centredHeight: labelHeight, context: context)
    }
    return image(of: context)
  }

  /// A strip of solid `accent`, `widthPx` by `heightPx`. The viewer crops it to the progress it shows when placing it.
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
  /// of the same size that is wholly transparent; steps outside 0...3 are held to that range. Premultiplied alpha, as
  /// every image here. `lengthPx` must be positive.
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

  /// `text` cut from the left, after a leading `…`, to the most characters whose line fits `maxWidth`; empty when not
  /// even the `…` fits.
  private static func fitted(_ text: String, font: CTFont, color: CGColor, maxWidth: CGFloat) -> CTLine {
    func candidate(_ characters: Int) -> CTLine {
      line(displayPath(text, home: "", maxCharacters: characters), font: font, color: color)
    }
    let whole = candidate(text.count)
    guard width(of: whole) > maxWidth else { return whole }
    // The widest cut that fits: `low` fits (0 is the empty line), `high` does not.
    var low = 0, high = text.count
    while high - low > 1 {
      let middle = (low + high) / 2
      if width(of: candidate(middle)) <= maxWidth { low = middle } else { high = middle }
    }
    return candidate(low)
  }

  /// Draws `line` in `box`, clipped to it: from its left edge, or centred across it when `centredAcross`; with the
  /// band `centredHeight` tall above the baseline centred down it, on a whole-pixel baseline.
  private static func draw(
    _ line: CTLine, in box: CGRect, centredAcross: Bool, centredHeight: CGFloat, context: CGContext
  ) {
    let x = centredAcross ? (box.midX - width(of: line) / 2).rounded() : box.minX
    let baseline = (box.midY + centredHeight / 2).rounded()
    context.saveGState()
    context.clip(to: box)
    // The context is flipped, so the text matrix flips glyphs back upright.
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    context.textPosition = CGPoint(x: x, y: baseline)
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

  private static func systemFont(points: Double, scale: Double) -> CTFont {
    NSFont.systemFont(ofSize: points * scale, weight: .medium) as CTFont
  }

  private static func srgb(_ r: UInt8, _ g: UInt8, _ b: UInt8, alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: alpha)
  }

  private static func image(of context: CGContext) -> CGImage {
    guard let image = context.makeImage() else { preconditionFailure("a bitmap context always makes an image") }
    return image
  }
}
