import AppKit

/// The size of the page and the device-pixel scale it is drawn at.
public struct LayoutMetrics: Equatable, Sendable {
  public var widthPx: Int
  /// Device pixels per point of the display.
  public var scale: Double
  /// The reader's zoom; 1 is the normal size.
  public var zoom: Double

  public init(widthPx: Int, scale: Double, zoom: Double) {
    self.widthPx = widthPx
    self.scale = scale
    self.zoom = zoom
  }
}

/// The columns of a page `widthPx` wide that its content column, `contentX` from the left and `contentWidth` wide, draws
/// in: the column with `marginPx` either side, as an inline code chip at a line's start reaches a little past its edge,
/// kept inside the page and at least one pixel wide. A page whose column and margins fill it draws in its whole width.
public func drawnColumns(widthPx: Int, contentX: Int, contentWidth: Int, marginPx: Int) -> Range<Int> {
  let widthPx = max(1, widthPx)
  let start = min(max(contentX - marginPx, 0), widthPx - 1)
  let end = min(max(contentX + contentWidth + marginPx, start + 1), widthPx)
  return start..<end
}

/// Sizes and fonts of the preview page, in device pixels. Values are written in points and multiplied
/// by scale and zoom, so the page is laid out directly in the pixels it is drawn in.
struct Typography {
  /// Device pixels per point: scale times zoom.
  let unit: CGFloat
  let widthPx: CGFloat
  /// Whether this is the raw page's, whose column runs from just inside the left edge (its line numbers close to it)
  /// across the page, rather than a centred column of at most 760 pt.
  let isRaw: Bool

  init(metrics: LayoutMetrics, raw: Bool = false) {
    unit = CGFloat(metrics.scale * metrics.zoom)
    widthPx = CGFloat(metrics.widthPx)
    isRaw = raw
  }

  func px(_ points: CGFloat) -> CGFloat { points * unit }

  // MARK: Page

  /// Space around the content column on every side.
  var margin: CGFloat { px(28) }
  /// The raw page's space left of its widest line number, and right of its text.
  var rawMarginLeft: CGFloat { px(9) }
  var rawMarginRight: CGFloat { px(12) }
  var contentWidth: CGFloat {
    isRaw ? max(1, widthPx - rawMarginLeft - rawMarginRight) : max(1, min(widthPx - 2 * margin, px(760)))
  }
  /// The left edge of the content column: centred in the page, or for the raw page `rawMarginLeft` in.
  var contentX: CGFloat { isRaw ? rawMarginLeft.rounded() : ((widthPx - contentWidth) / 2).rounded(.down) }

  // MARK: Text

  var bodySize: CGFloat { px(15) }
  var codeSize: CGFloat { px(13) }
  var lineSpacing: CGFloat { px(3) }
  /// Space after a block.
  var blockGap: CGFloat { px(8) }
  /// Space after a block inside a list item, so items sit closer than paragraphs.
  var listGap: CGFloat { px(4) }

  func headingSize(level: Int) -> CGFloat {
    switch level {
    case 1: px(30)
    case 2: px(22)
    case 3: px(18)
    default: px(15)
    }
  }

  func headingSpaceBefore(level: Int) -> CGFloat {
    level <= 2 ? px(16) : px(10)
  }

  // MARK: Blocks

  var codePaddingX: CGFloat { px(12) }
  var codePaddingY: CGFloat { px(10) }
  var codeCornerRadius: CGFloat { px(8) }
  /// Inline code's chip: its corner radius, how far it reaches above the code font's ascender and below its
  /// descender, and how far it reaches past the code on either side, which is also the extra space between the code
  /// and the text around it.
  var inlineCodeCornerRadius: CGFloat { px(4) }
  var inlineCodeInsetY: CGFloat { px(1) }
  var inlineCodePaddingX: CGFloat { px(3) }
  /// Space between two chips that touch in the source, such as neighbouring `<kbd>` keys.
  var chipGap: CGFloat { px(2) }
  /// Space between the lines of a wrapped table cell: room for the chips of both lines to reach `inlineCodeInsetY`
  /// past their text, and a pixel between them.
  var tableLineSpacing: CGFloat { (2 * inlineCodeInsetY + 1).rounded(.up) }

  /// How far a list in body text sets its marker column in from the margin. A nested list's marker column starts at
  /// its item's text instead.
  var listMarkerInset: CGFloat { px(8) }
  /// The marker column's width, which is also how far each nesting level moves the text: wider only for ordered
  /// lists whose numbers need it.
  var listMarkerColumn: CGFloat { px(24) }
  /// Space between a marker's right edge and the item's text.
  var listMarkerGap: CGFloat { px(10) }
  /// The diameter of a disc or ring bullet; a square bullet's side is 0.9 of it.
  var bulletSize: CGFloat { px(5) }
  var taskBoxSize: CGFloat { px(14) }
  var taskBoxCornerRadius: CGFloat { px(3) }
  /// The outline of an open task box: 1.5 px at scale 2, never under one pixel.
  var taskBoxLine: CGFloat { max(1, px(0.75)) }

  /// Footnote text, relative to body text.
  var footnoteScale: CGFloat { 0.9 }
  /// Space between a footnote's number and its text.
  var footnoteNumberGap: CGFloat { px(6) }

  /// Indent of quoted and alert text from the bar's left edge.
  var quoteIndent: CGFloat { px(16) }
  var barWidth: CGFloat { px(3) }
  var alertPaddingY: CGFloat { px(8) }
  /// Space above and below a thematic break's line.
  var ruleSpace: CGFloat { px(12) }
  var ruleThickness: CGFloat { max(1, px(1).rounded()) }
  var frontMatterPaddingX: CGFloat { px(10) }
  var frontMatterPaddingY: CGFloat { px(5) }
  var frontMatterCornerRadius: CGFloat { px(6) }
  var hairline: CGFloat { max(1, (unit / 2).rounded()) }
  var tableCellPaddingX: CGFloat { px(8) }
  var tableCellPaddingY: CGFloat { px(5) }

  // MARK: Raw page

  /// Space between the raw page's line numbers and its text.
  var gutterGap: CGFloat { px(12) }

  // MARK: Fonts

  /// A font at `size` pixels: the system font, or the monospaced system font when `monospaced`.
  func font(size: CGFloat, bold: Bool, italic: Bool, monospaced: Bool) -> NSFont {
    var font =
      monospaced
      ? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
      : NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
    if italic {
      let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
      font = NSFont(descriptor: descriptor, size: size) ?? font
    }
    return font
  }
}
