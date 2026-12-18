import AppKit
import CoreGraphics
import CoreText
import RexmdLayout
import RexmdScroll
import RexmdTerminal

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
    layout: ChromeLayout, widthPx: Int, path: String, mode: ViewMode, theme: Theme, scale: Double,
    note: BarNote? = nil, hover: BarHover? = nil
  ) -> CGImage {
    precondition(widthPx > 0 && layout.barHeightPx > 0, "a bar has a positive width and height")
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: layout.barHeightPx)
    let rowsAbove = layout.barHeightPx - layout.progressHeightPx
    context.setFillColor(srgb(theme.background.r, theme.background.g, theme.background.b))
    context.fill(CGRect(x: 0, y: 0, width: widthPx, height: rowsAbove))
    context.setFillColor(srgb(theme.border.r, theme.border.g, theme.border.b))
    context.fill(CGRect(x: 0, y: rowsAbove, width: widthPx, height: layout.progressHeightPx))

    // A note takes the right end of the path's room, and the path is fitted to what is left, so they never overlap.
    if let note { drawNote(note, layout: layout, theme: theme, scale: scale, rowsAbove: rowsAbove, context: context) }
    let pathWidth = pathWidthPx(layout: layout, scale: scale, note: note)
    if pathWidth > 0 {
      let font = systemFont(points: 13, scale: scale)
      // A hovered path reads as a link: it reveals the file in Finder.
      let tint = hover == .path ? theme.accent : theme.muted
      let color = srgb(tint.r, tint.g, tint.b)
      let shown = fitted(path, font: font, color: color, maxWidth: CGFloat(pathWidth))
      let box = CGRect(x: layout.pathLeftPx, y: 0, width: pathWidth, height: rowsAbove)
      let clip = CGRect(x: layout.pathLeftPx, y: 0, width: pathWidth, height: layout.barHeightPx)
      let origin = CGPoint(x: box.minX, y: baseline(of: font, in: box))
      draw(shown, at: origin, clip: clip, context: context)
      if hover == .path {
        let thickness = max(1, (scale).rounded())
        context.setFillColor(color)
        context.fill(CGRect(x: origin.x, y: (origin.y + 2 * scale).rounded(), width: min(width(of: shown), CGFloat(pathWidth)), height: thickness))
      }
    }

    let control = layout.rawSegment.union(layout.previewSegment)
    guard control.width > 0, control.height > 0 else { return image(of: context) }
    let radius = min(6 * scale, layout.rawSegment.width / 2, control.height / 2)
    let segments = [(ViewMode.raw, layout.rawSegment, "raw"), (.preview, layout.previewSegment, "preview")]
    for (segmentMode, segment, label) in segments {
      let isActive = segmentMode == mode
      let font = systemFont(points: 13, scale: scale, weight: isActive ? .medium : .regular)
      if isActive || hover == .segment(segmentMode) {
        // The hovered segment gets a fainter fill than the selected one, so the toggle reads as clickable.
        context.addPath(CGPath(roundedRect: segment, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setFillColor(
          srgb(theme.chipBackground.r, theme.chipBackground.g, theme.chipBackground.b, alpha: isActive ? 1 : 0.5))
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

  /// The page pixels the path's text covers along the bar, for clicking it: from its left edge to the end of the text
  /// as drawn (shortened to fit, and fitted around `note`); nil when no path is drawn.
  public static func pathExtent(
    layout: ChromeLayout, path: String, scale: Double, note: BarNote?
  ) -> Range<Int>? {
    let pathWidth = pathWidthPx(layout: layout, scale: scale, note: note)
    guard pathWidth > 0, !path.isEmpty else { return nil }
    let shown = fitted(path, font: systemFont(points: 13, scale: scale), color: srgb(0, 0, 0), maxWidth: CGFloat(pathWidth))
    let end = layout.pathLeftPx + Int(min(width(of: shown), CGFloat(pathWidth)).rounded(.up))
    return layout.pathLeftPx..<max(layout.pathLeftPx, end)
  }

  /// The width the path may take: up to 8 pt before the note, or `pathMaxWidthPx` without one.
  private static func pathWidthPx(layout: ChromeLayout, scale: Double, note: BarNote?) -> Int {
    guard let note, let left = noteBox(note, layout: layout, scale: scale, rowsAbove: 1)?.minX else {
      return layout.pathMaxWidthPx
    }
    return min(layout.pathMaxWidthPx, Int(left) - Int((8 * scale).rounded()) - layout.pathLeftPx)
  }

  /// A note's font: 13 pt medium for text, 11 pt for a key cap.
  private static func noteFont(_ note: BarNote, scale: Double) -> CTFont {
    switch note {
    case .text, .faint: systemFont(points: 13, scale: scale)
    case .keyHint: systemFont(points: 11, scale: scale)
    }
  }

  /// Where a note goes: ending 8 pt left of the toggle, the rows above the edge high. A key cap is 18 pt tall and at
  /// least as wide, with 5 pt either side of its letter. Nil when there is no room for it.
  private static func noteBox(_ note: BarNote, layout: ChromeLayout, scale: Double, rowsAbove: Int) -> CGRect? {
    let right = layout.rawSegment.minX - (8 * scale).rounded()
    let width: CGFloat
    switch note {
    case .text(let text), .faint(let text):
      width = Self.width(of: line(text, font: noteFont(note, scale: scale), color: srgb(0, 0, 0)))
    case .keyHint(let key):
      let letter = Self.width(of: line(key, font: noteFont(note, scale: scale), color: srgb(0, 0, 0)))
      width = max((18 * scale).rounded(), (letter + 10 * scale).rounded())
    }
    let box = CGRect(x: (right - width).rounded(), y: 0, width: width, height: CGFloat(rowsAbove))
    return box.minX >= CGFloat(layout.pathLeftPx) ? box : nil
  }

  /// A bar's note: `Copied` or a zoom level in `accent`, a faint note in `muted`, or a key cap (a rounded `border` outline with the key's letter
  /// in `muted`), centred in the rows above the edge as the path is.
  private static func drawNote(
    _ note: BarNote, layout: ChromeLayout, theme: Theme, scale: Double, rowsAbove: Int, context: CGContext
  ) {
    guard let box = noteBox(note, layout: layout, scale: scale, rowsAbove: rowsAbove), box.height > 0 else { return }
    let font = noteFont(note, scale: scale)
    switch note {
    case .text(let text), .faint(let text):
      let color = note == .text(text) ? theme.accent : theme.muted
      let label = line(text, font: font, color: srgb(color.r, color.g, color.b))
      draw(label, at: CGPoint(x: box.minX, y: baseline(of: font, in: box)), clip: box.insetBy(dx: -1, dy: 0), context: context)
    case .keyHint(let key):
      let capHeight = min((18 * scale).rounded(), box.height)
      let cap = CGRect(x: box.minX, y: ((box.height - capHeight) / 2).rounded(), width: box.width, height: capHeight)
      let outline = cap.insetBy(dx: 0.5, dy: 0.5)
      let radius = 4 * scale
      context.addPath(CGPath(roundedRect: outline, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.setStrokeColor(srgb(theme.border.r, theme.border.g, theme.border.b))
      context.setLineWidth(max(1, scale.rounded() / 2))
      context.strokePath()
      let label = line(key, font: font, color: srgb(theme.muted.r, theme.muted.g, theme.muted.b))
      let origin = CGPoint(x: (cap.midX - width(of: label) / 2).rounded(), y: baseline(of: font, in: cap))
      draw(label, at: origin, clip: cap, context: context)
    }
  }

  /// The find panel, an image of `layout.box`'s size on transparency: a rounded box (the bar's `background`, a 1 px `border`
  /// outline, 10 pt corners) with, left to right, the query in 14 pt `foreground` and an `accent` caret after it (the hint
  /// `Find` in `muted` while it is empty), the count right-aligned in 13 pt `muted`, a divider in `border`, and the
  /// previous, next and close buttons: thin chevrons and an x drawn as paths in `muted`. The `hover`ed button has a brighter
  /// icon and a faint rounded fill behind it. A query wider than its room shows its end, so the caret stays in view; a
  /// selected query has an `accent` wash behind it and no caret; the count is left out when it would crowd the query.
  /// The image is premultiplied RGBA; `straightRGBA(_:)` gives the bytes to transmit.
  public static func findPanel(
    layout: FindPanelLayout, content: FindPanelContent, hover: FindPanelTarget?, theme: Theme, scale: Double
  ) -> CGImage {
    let widthPx = max(1, Int(layout.box.width)), heightPx = max(1, Int(layout.box.height))
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: heightPx)
    // Drawn in the panel's own coordinates.
    context.translateBy(x: -layout.box.minX, y: -layout.box.minY)
    let box = layout.box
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

    drawFindText(content, layout: layout, theme: theme, scale: scale, context: context)

    let dividerHeight = (box.height * 0.5).rounded()
    context.setFillColor(srgb(theme.border.r, theme.border.g, theme.border.b))
    context.fill(
      CGRect(
        x: layout.dividerX, y: (box.midY - dividerHeight / 2).rounded(), width: max(1, scale.rounded() / 2),
        height: dividerHeight))
    let buttons: [(FindPanelTarget, CGRect)] = [
      (.previous, layout.previousButton), (.next, layout.nextButton), (.close, layout.closeButton),
    ]
    for (target, button) in buttons {
      let isHovered = hover == target
      let tint = isHovered ? mix(theme.muted, theme.foreground, 0.7) : theme.muted
      if isHovered {
        let size = min(button.width, box.height) - (4 * scale).rounded()
        let wash = CGRect(x: button.midX - size / 2, y: box.midY - size / 2, width: size, height: size)
        context.addPath(CGPath(roundedRect: wash, cornerWidth: 6 * scale, cornerHeight: 6 * scale, transform: nil))
        context.setFillColor(srgb(theme.foreground.r, theme.foreground.g, theme.foreground.b, alpha: 0.1))
        context.fillPath()
      }
      drawIcon(target, center: CGPoint(x: button.midX, y: box.midY), color: srgb(tint.r, tint.g, tint.b), scale: scale, context: context)
    }
    return image(of: context)
  }

  /// The panel's query and count, in the room `layout` gives them.
  private static func drawFindText(
    _ content: FindPanelContent, layout: FindPanelLayout, theme: Theme, scale: Double, context: CGContext
  ) {
    let box = layout.box
    let pad = (10 * scale).rounded()
    var textRight = layout.textRightPx
    if !content.count.isEmpty {
      let font = systemFont(points: 13, scale: scale, weight: .regular)
      let count = line(content.count, font: font, color: srgb(theme.muted.r, theme.muted.g, theme.muted.b))
      let countWidth = width(of: count)
      // Left out when it would crowd the query out of a narrow panel.
      if countWidth + pad <= (layout.textRightPx - layout.textLeftPx) / 2 {
        let origin = CGPoint(x: (textRight - countWidth).rounded(), y: baseline(of: font, in: box))
        draw(count, at: origin, clip: box, context: context)
        textRight = origin.x - pad
      }
    }
    let area = CGRect(x: layout.textLeftPx, y: box.minY, width: max(0, textRight - layout.textLeftPx), height: box.height)
    guard area.width > 0 else { return }
    let font = systemFont(points: 14, scale: scale, weight: .regular)
    let textBaseline = baseline(of: font, in: box)
    let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
    let caretWidth = max(1, scale.rounded())
    let caret = srgb(theme.accent.r, theme.accent.g, theme.accent.b)
    var caretX = area.minX
    if content.query.isEmpty {
      let hint = line("Find", font: font, color: srgb(theme.muted.r, theme.muted.g, theme.muted.b))
      draw(hint, at: CGPoint(x: area.minX + caretWidth + (3 * scale).rounded(), y: textBaseline), clip: area, context: context)
    } else {
      let text = line(content.query, font: font, color: srgb(theme.foreground.r, theme.foreground.g, theme.foreground.b))
      let textWidth = width(of: text)
      let x = textWidth + caretWidth <= area.width ? area.minX : (area.maxX - textWidth - caretWidth).rounded()
      if content.isSelected {
        context.setFillColor(srgb(theme.accent.r, theme.accent.g, theme.accent.b, alpha: 0.3))
        context.fill(
          CGRect(x: x, y: textBaseline - ascent, width: textWidth, height: ascent + descent).intersection(area))
      }
      draw(text, at: CGPoint(x: x, y: textBaseline), clip: area, context: context)
      caretX = (x + textWidth).rounded()
    }
    guard !content.isSelected || content.query.isEmpty else { return }
    context.setFillColor(caret)
    context.fill(
      CGRect(x: caretX, y: textBaseline - ascent, width: caretWidth, height: ascent + descent).intersection(area))
  }

  /// A button's icon about `center`: a chevron up (previous) or down (next), or an x (close), as a round-capped stroke
  /// about 1.5 pt thick.
  private static func drawIcon(_ target: FindPanelTarget, center: CGPoint, color: CGColor, scale: Double, context: CGContext) {
    let path = CGMutablePath()
    switch target {
    case .previous, .next:
      let halfWidth = 5 * scale, halfHeight = 2.6 * scale
      let tip = target == .previous ? -halfHeight : halfHeight
      path.move(to: CGPoint(x: center.x - halfWidth, y: center.y - tip))
      path.addLine(to: CGPoint(x: center.x, y: center.y + tip))
      path.addLine(to: CGPoint(x: center.x + halfWidth, y: center.y - tip))
    case .close:
      let half = 4.5 * scale
      path.move(to: CGPoint(x: center.x - half, y: center.y - half))
      path.addLine(to: CGPoint(x: center.x + half, y: center.y + half))
      path.move(to: CGPoint(x: center.x + half, y: center.y - half))
      path.addLine(to: CGPoint(x: center.x - half, y: center.y + half))
    case .field: return
    }
    context.addPath(path)
    context.setStrokeColor(color)
    context.setLineWidth(max(1, 1.5 * scale))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()
  }

  /// `from` moved `fraction` of the way to `to`.
  static func mix(_ from: RGB, _ to: RGB, _ fraction: Double) -> RGB {
    func channel(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) + (Double(b) - Double(a)) * fraction).rounded()) }
    return RGB(r: channel(from.r, to.r), g: channel(from.g, to.g), b: channel(from.b, to.b))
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
    return roundedBar(widthPx: widthPx, heightPx: lengthPx, theme: theme, opacityStep: opacityStep)
  }

  /// The sideways indicator of a diagram sliding over the page, as an image of its own: a fully rounded bar `widthPx`
  /// by `heightPx`, as the page draws a code block's indicator, `foreground` at 45 % at step 3 and fainter by thirds.
  public static func sidewaysThumb(widthPx: Int, heightPx: Int, theme: Theme, opacityStep: Int) -> CGImage {
    precondition(widthPx > 0 && heightPx > 0, "a thumb has a positive width and length")
    return roundedBar(widthPx: widthPx, heightPx: heightPx, theme: theme, opacityStep: opacityStep)
  }

  private static func roundedBar(widthPx: Int, heightPx: Int, theme: Theme, opacityStep: Int) -> CGImage {
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: heightPx)
    let rect = CGRect(x: 0, y: 0, width: widthPx, height: heightPx)
    context.clear(rect)
    let alpha = 0.45 * Double(min(max(opacityStep, 0), 3)) / 3
    if alpha > 0 {
      let radius = CGFloat(min(widthPx, heightPx)) / 2
      context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.setFillColor(srgb(theme.foreground.r, theme.foreground.g, theme.foreground.b, alpha: alpha))
      context.fillPath()
    }
    return image(of: context)
  }

  /// The link footer: a small rounded box in the bar's `background` with a 1 px `border` outline and 5 pt corners,
  /// holding one line in 12 pt medium `muted` (the bar's font, a point smaller): the link's `destination` and, when
  /// there is one, the `hint` after a separator (`linkFooterLabel`). The box is as wide as its text needs plus 8 pt a
  /// side, at most `maxWidthPx`: a destination too long for that is shortened in the middle and the hint is kept. The
  /// corners are transparent. With `hintActive` (Cmd held) the hint is drawn in `accent` instead of `muted`. The image
  /// is premultiplied RGBA; `straightRGBA(_:)` gives the bytes to transmit. `maxWidthPx` must be positive.
  public static func linkFooter(
    destination: String, hint: String?, hintActive: Bool = false, maxWidthPx: Int, theme: Theme, scale: Double
  ) -> CGImage {
    precondition(maxWidthPx > 0, "a link footer has a positive width")
    let font = systemFont(points: 12, scale: scale)
    let color = srgb(theme.muted.r, theme.muted.g, theme.muted.b)
    let padX = (8 * scale).rounded(), padY = (4 * scale).rounded()
    let label = linkFooterLabel(
      destination: destination, hint: hint, maxWidth: max(0, Double(CGFloat(maxWidthPx) - 2 * padX)),
      width: { Double(width(of: line($0, font: font, color: color))) })
    let text = line(label, font: font, color: color)
    let widthPx = max(1, min(maxWidthPx, Int((width(of: text) + 2 * padX).rounded(.up))))
    let heightPx = max(1, Int((CTFontGetAscent(font) + CTFontGetDescent(font) + 2 * padY).rounded(.up)))
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: heightPx)
    let box = CGRect(x: 0, y: 0, width: widthPx, height: heightPx)
    context.clear(box)
    let radius = min(5 * scale, box.height / 2)
    context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.setFillColor(srgb(theme.background.r, theme.background.g, theme.background.b))
    context.fillPath()
    let outline = box.insetBy(dx: 0.5, dy: 0.5)
    let outlineRadius = max(0, radius - 0.5)
    context.addPath(CGPath(roundedRect: outline, cornerWidth: outlineRadius, cornerHeight: outlineRadius, transform: nil))
    context.setStrokeColor(srgb(theme.border.r, theme.border.g, theme.border.b))
    context.setLineWidth(1)
    context.strokePath()
    let inside = box.insetBy(dx: padX, dy: 0)
    let textBaseline = baseline(of: font, in: box)
    if hintActive, let hint, label.hasSuffix(hint) {
      // The destination (and separator) stay muted; the hint takes the accent colour.
      let lead = line(String(label.dropLast(hint.count)), font: font, color: color)
      let lit = line(hint, font: font, color: srgb(theme.accent.r, theme.accent.g, theme.accent.b))
      draw(lead, at: CGPoint(x: inside.minX, y: textBaseline), clip: inside, context: context)
      draw(lit, at: CGPoint(x: inside.minX + width(of: lead), y: textBaseline), clip: inside, context: context)
    } else {
      draw(text, at: CGPoint(x: inside.minX, y: textBaseline), clip: inside, context: context)
    }
    return image(of: context)
  }

  /// The copy button of a hovered code block, on transparency: a rounded `CodeCopyButton.sizePoints` square with the code
  /// block's `codeBackground` a shade lighter (toward the page's own colour on a light theme), a 1 px `border` outline and
  /// 6 pt corners, and a copy icon (two overlapping rounded rectangles, drawn as paths) in `muted`, brighter in the
  /// `hover` state. In the `copied` state the box grows to the left to hold `Copied` in 12 pt `accent`, and the icon is a
  /// check mark in `accent`. The icon stays centred in the square at the image's right end. With the `expand` icon (a
  /// diagram's button) the icon is two diagonal arrows pointing out instead, and there is no copied state. The image is
  /// premultiplied RGBA; `straightRGBA(_:)` gives the bytes to transmit.
  public static func codeCopyButton(
    state: CodeCopyState, icon: CodeCopyIcon = .copy, theme: Theme, scale: Double
  ) -> CGImage {
    let size = CGFloat(CodeCopyButton.sizePx(scale: scale))
    let font = systemFont(points: 12, scale: scale)
    let accent = srgb(theme.accent.r, theme.accent.g, theme.accent.b)
    let label = line("Copied", font: font, color: accent)
    let labelRoom = state == .copied ? (8 * scale).rounded() + width(of: label).rounded(.up) : 0
    let widthPx = max(1, Int(size + labelRoom))
    let heightPx = max(1, Int(size))
    let context = topDownContext(data: nil, widthPx: widthPx, heightPx: heightPx)
    let box = CGRect(x: 0, y: 0, width: widthPx, height: heightPx)
    context.clear(box)
    let radius = min((6 * scale).rounded(), size / 2)
    let fill = theme.isDark
      ? mix(theme.codeBackground, theme.foreground, 0.07) : mix(theme.codeBackground, theme.background, 0.7)
    context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.setFillColor(srgb(fill.r, fill.g, fill.b))
    context.fillPath()
    let outline = box.insetBy(dx: 0.5, dy: 0.5)
    context.addPath(
      CGPath(roundedRect: outline, cornerWidth: max(0, radius - 0.5), cornerHeight: max(0, radius - 0.5), transform: nil))
    context.setStrokeColor(srgb(theme.border.r, theme.border.g, theme.border.b))
    context.setLineWidth(1)
    context.strokePath()

    let center = CGPoint(x: box.maxX - size / 2, y: box.midY)
    if state == .copied {
      let origin = CGPoint(x: (8 * scale).rounded(), y: baseline(of: font, in: box))
      draw(label, at: origin, clip: CGRect(x: 0, y: 0, width: box.maxX - size, height: box.height), context: context)
      let path = CGMutablePath()
      path.move(to: CGPoint(x: center.x - 4.5 * scale, y: center.y + 0.2 * scale))
      path.addLine(to: CGPoint(x: center.x - 1.4 * scale, y: center.y + 3.3 * scale))
      path.addLine(to: CGPoint(x: center.x + 4.5 * scale, y: center.y - 3.5 * scale))
      context.addPath(path)
      context.setStrokeColor(accent)
      context.setLineWidth(max(1, 1.6 * scale))
      context.setLineCap(.round)
      context.setLineJoin(.round)
      context.strokePath()
      return image(of: context)
    }
    let tint = state == .hover ? mix(theme.muted, theme.foreground, 0.7) : theme.muted
    if icon == .expand {
      drawExpandIcon(center: center, color: srgb(tint.r, tint.g, tint.b), scale: scale, context: context)
      return image(of: context)
    }
    let side = 8 * scale, step = 3 * scale, corner = 2 * scale
    let back = CGRect(x: center.x - 5.5 * scale, y: center.y - 5.5 * scale, width: side, height: side)
    let front = back.offsetBy(dx: step, dy: step)
    context.setLineWidth(max(1, 1.3 * scale))
    context.setStrokeColor(srgb(tint.r, tint.g, tint.b))
    context.addPath(CGPath(roundedRect: back, cornerWidth: corner, cornerHeight: corner, transform: nil))
    context.strokePath()
    // The front sheet hides the part of the back one it overlaps.
    context.addPath(CGPath(roundedRect: front, cornerWidth: corner, cornerHeight: corner, transform: nil))
    context.setFillColor(srgb(fill.r, fill.g, fill.b))
    context.fillPath()
    context.addPath(CGPath(roundedRect: front, cornerWidth: corner, cornerHeight: corner, transform: nil))
    context.strokePath()
    return image(of: context)
  }

  /// The path `text` shortened by `displayPath` until its line fits `maxWidth`.
  private static func fitted(_ text: String, font: CTFont, color: CGColor, maxWidth: CGFloat) -> CTLine {
    // The path of the file.
    let shown = displayDestination(text, maxWidth: Double(maxWidth)) {
      Double(width(of: line($0, font: font, color: color)))
    }
    return line(shown, font: font, color: color)
  }

  /// The whole-pixel baseline for a line in `font` in `box`: its line box (ascent over descent) centred down `box`,
  /// then raised, when the line box is taller than `box`, until its descent ends within `box`, so descenders are
  /// whole and only the tallest marks (an accent on a capital) can reach past the top.
  static func baseline(of font: CTFont, in box: CGRect) -> CGFloat {
    let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
    let centred = (box.midY - (ascent + descent) / 2 + ascent).rounded()
    return min(centred, box.maxY - descent.rounded(.up))
  }

  /// Draws `line` with its baseline starting at `origin`, clipped to `clip`.
  static func draw(_ line: CTLine, at origin: CGPoint, clip: CGRect, context: CGContext) {
    context.saveGState()
    context.clip(to: clip)
    // The context is flipped, so the text matrix flips glyphs back upright.
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    context.textPosition = origin
    CTLineDraw(line, context)
    context.restoreGState()
  }

  static func line(_ text: String, font: CTFont, color: CGColor) -> CTLine {
    let attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ]
    return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
  }

  static func width(of line: CTLine) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
  }

  static func systemFont(points: Double, scale: Double, weight: NSFont.Weight = .medium) -> CTFont {
    NSFont.systemFont(ofSize: points * scale, weight: weight) as CTFont
  }

  static func srgb(_ r: UInt8, _ g: UInt8, _ b: UInt8, alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: alpha)
  }

  static func image(of context: CGContext) -> CGImage {
    guard let image = context.makeImage() else { preconditionFailure("a bitmap context always makes an image") }
    return image
  }
}
