import AppKit

/// A list item's bullet or task box, drawn as a block decoration beside the item's first line. Measures are in device
/// pixels.
struct ListMarker {
  enum Shape {
    case disc, ring, square
    case taskBox(checked: Bool)
  }

  var shape: Shape
  /// The width and height of the shape.
  var size: CGFloat
  /// How far the shape's centre sits above the baseline of the line it marks.
  var centerAboveBaseline: CGFloat
  /// The fill of a bullet or a checked box, or the outline of an open box.
  var color: CGColor
  /// The thickness of a ring or of an open box's outline.
  var line: CGFloat
  /// A task box's corner radius.
  var cornerRadius: CGFloat = 0
  /// The tick in a checked box.
  var tick: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

  /// A task box for an item in text set in `font`, centred on the font's cap height: filled with `accent` and ticked
  /// when `checked`, otherwise a `muted` outline.
  static func taskBox(checked: Bool, font: NSFont, theme: Theme, typography: Typography) -> ListMarker {
    ListMarker(
      shape: .taskBox(checked: checked), size: typography.taskBoxSize.rounded(), centerAboveBaseline: font.capHeight / 2,
      color: (checked ? theme.accent : theme.muted).cgColor, line: typography.taskBoxLine,
      cornerRadius: typography.taskBoxCornerRadius)
  }

  /// The `muted` bullet of an unordered list `depth` lists deep, 1 being a list in body text, centred on the x-height
  /// of `font`: a disc, then a ring, then a square from the third level on.
  static func bullet(depth: Int, font: NSFont, theme: Theme, typography: Typography) -> ListMarker {
    ListMarker(
      shape: depth <= 1 ? .disc : depth == 2 ? .ring : .square, size: typography.bulletSize.rounded(),
      centerAboveBaseline: font.xHeight / 2, color: theme.muted.cgColor, line: max(1, typography.px(1).rounded()))
  }

  /// Draws the shape filling `box`, which is in whole pixels.
  func draw(in box: CGRect, context: CGContext) {
    context.setFillColor(color)
    switch shape {
    case .disc:
      context.fillEllipse(in: box)
    case .ring:
      // The inner circle cut out of the outer one, so the outer edge stays where it is.
      context.addEllipse(in: box)
      context.addEllipse(in: box.insetBy(dx: line, dy: line))
      context.fillPath(using: .evenOdd)
    case .square:
      let side = (size * 0.9).rounded()
      let inset = ((size - side) / 2).rounded(.down)
      context.fill(CGRect(x: box.minX + inset, y: box.minY + inset, width: side, height: side))
    case .taskBox(let checked):
      context.addPath(CGPath(roundedRect: box, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
      if checked {
        context.fillPath()
        let tick = CGMutablePath()
        tick.move(to: CGPoint(x: box.minX + 0.27 * box.width, y: box.minY + 0.53 * box.height))
        tick.addLine(to: CGPoint(x: box.minX + 0.44 * box.width, y: box.minY + 0.70 * box.height))
        tick.addLine(to: CGPoint(x: box.minX + 0.75 * box.width, y: box.minY + 0.33 * box.height))
        context.setStrokeColor(self.tick)
        context.setLineWidth(0.13 * box.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(tick)
        context.strokePath()
      } else {
        let inner = box.insetBy(dx: line, dy: line), innerRadius = max(0, cornerRadius - line)
        context.addPath(CGPath(roundedRect: inner, cornerWidth: innerRadius, cornerHeight: innerRadius, transform: nil))
        context.fillPath(using: .evenOdd)
      }
    }
  }
}
