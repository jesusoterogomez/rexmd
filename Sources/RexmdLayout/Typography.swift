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

/// Sizes and fonts of the preview page, in device pixels. Values are written in points and multiplied
/// by scale and zoom, so the page is laid out directly in the pixels it is drawn in.
struct Typography {
  /// Device pixels per point: scale times zoom.
  let unit: CGFloat
  let widthPx: CGFloat

  init(metrics: LayoutMetrics) {
    unit = CGFloat(metrics.scale * metrics.zoom)
    widthPx = CGFloat(metrics.widthPx)
  }

  func px(_ points: CGFloat) -> CGFloat { points * unit }

  // MARK: Page

  /// Space around the content column on every side.
  var margin: CGFloat { px(28) }
  var contentWidth: CGFloat { max(1, min(widthPx - 2 * margin, px(760))) }
  /// The left edge of the content column, centred in the page.
  var contentX: CGFloat { ((widthPx - contentWidth) / 2).rounded(.down) }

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
  /// Indent of a list item's content from the item's left edge.
  var listIndent: CGFloat { px(22) }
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
