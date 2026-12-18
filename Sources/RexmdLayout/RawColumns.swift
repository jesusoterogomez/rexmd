import AppKit
import CoreText

/// The columns of a raw page `widthPx` wide that its text draws in: from the page's left edge (the line numbers'
/// side) through `contentX` plus `textWidth` (its widest line, `RawColumns`) and `endPx` past it, kept inside the
/// page. The whole width when `textWidth` is unknown (nil) or wider than the content column, `contentWidth`, as a
/// line that wraps runs to the column's edge.
public func rawDrawnColumns(
  widthPx: Int, contentX: CGFloat, contentWidth: CGFloat, textWidth: CGFloat?, endPx: CGFloat
) -> Range<Int> {
  let widthPx = max(1, widthPx)
  guard let textWidth, textWidth <= contentWidth else { return 0..<widthPx }
  return 0..<min(widthPx, max(1, Int((contentX + textWidth + endPx).rounded(.up))))
}

/// How wide the raw page's text can get, so tiles of a wide pane need cover only the columns it is drawn in
/// (`Page.drawnColumns`) without the raw page wrapping any differently.
///
/// The raw page draws every source line in one monospaced font (regular, or bold for headings), so a line of
/// characters that font draws one advance wide is exactly its column count of advances wide, tabs expanded as
/// `RawBuilder` expands them. A line with a character the font may draw otherwise (one it has no glyph for, so another
/// font draws it; a combining mark; a control character, shown as its Control Pictures symbol) is measured with Core
/// Text instead, up to `measuredLineLimit` of them; past that the width is unknown, and the page keeps its whole width.
@MainActor enum RawColumns {
  /// Columns between tab stops, as `RawBuilder` expands tabs.
  static let tabWidth = 4

  /// The left edge of a raw line's text, from the content column's left: right of the widest line number of a
  /// document of `lineCount` lines, and the gap after it.
  static func textX(lineCount: Int, font: NSFont, gutterGap: CGFloat) -> CGFloat {
    // Every digit is as wide as "0" in a monospaced font.
    let digits = String(max(1, lineCount)).count
    let numberWidth = NSAttributedString(string: String(repeating: "0", count: digits), attributes: [.font: font])
      .size().width.rounded(.up)
    return numberWidth + gutterGap
  }

  /// Lines with a character of another width measured at most: past them, the width is left unknown, so building a
  /// raw page of such text takes no more than a few milliseconds longer.
  static let measuredLineLimit = 200

  /// The width of the widest line of `source` in `fonts` (the widest it is in any of them), tabs expanded; nil when
  /// more than `measuredLineLimit` lines have a character the fonts may not draw one advance wide (`isOneAdvance`).
  /// Such a line is measured as Core Text lays it out, with the font another font stands in for, and given one more
  /// advance to spare.
  static func widestLine(of source: [UInt8], fonts: [NSFont]) -> CGFloat? {
    var checker = AdvanceChecker(fonts: fonts)
    let advance = checker.advances.max() ?? 0
    var widestColumns = 0
    var widestMeasured: CGFloat = 0
    var measured = 0
    var start = 0
    while start <= source.count {
      var end = start
      var isPlain = true
      while end < source.count, source[end] != 0x0A, source[end] != 0x0D {
        let byte = source[end]
        if byte >= 0x80 || (byte < 0x20 && byte != 0x09) || byte == 0x7F { isPlain = false }
        end += 1
      }
      var columns = 0
      if isPlain {
        for byte in source[start..<end] {
          columns += byte == 0x09 ? tabWidth - columns % tabWidth : 1
        }
      } else {
        let text = String(decoding: source[start..<end], as: UTF8.self)
        var needsMeasuring = false
        for scalar in text.unicodeScalars {
          switch scalar.value {
          case 0x09: columns += tabWidth - columns % tabWidth
          // Shown as their Control Pictures symbols (`RawBuilder.displayable`).
          case 0x00..<0x20, 0x7F:
            needsMeasuring = true
            columns += 1
          // Shown as a space.
          case 0x20..<0x7F, 0x85, 0x2028, 0x2029: columns += 1
          default:
            if !checker.isOneAdvance(scalar) { needsMeasuring = true }
            columns += 1
          }
        }
        if needsMeasuring {
          measured += 1
          guard measured <= measuredLineLimit else { return nil }
          let text = shown(text)
          for font in fonts {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            widestMeasured = max(widestMeasured, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + advance)
          }
          columns = 0
        }
      }
      widestColumns = max(widestColumns, columns)
      guard end < source.count else { break }
      start = end + (source[end] == 0x0D && end + 1 < source.count && source[end + 1] == 0x0A ? 2 : 1)
    }
    return max(CGFloat(widestColumns) * advance, widestMeasured)
  }

  /// `line` as the raw page shows it (`RawBuilder.displayable`): tabs expanded to spaces, C0 controls and DEL as their
  /// Control Pictures symbols, U+0085, U+2028 and U+2029 as a space.
  private static func shown(_ line: String) -> String {
    var result = String.UnicodeScalarView()
    var column = 0
    for scalar in line.unicodeScalars {
      switch scalar.value {
      case 0x09:
        let spaces = tabWidth - column % tabWidth
        result.append(contentsOf: repeatElement(" ", count: spaces))
        column += spaces
        continue
      case 0x00..<0x20: result.append(Unicode.Scalar(0x2400 + scalar.value) ?? "\u{FFFD}")
      case 0x7F: result.append("\u{2421}")
      case 0x85, 0x2028, 0x2029: result.append(" ")
      default: result.append(scalar)
      }
      column += 1
    }
    return String(result)
  }

  /// One advance of `font`, the width of each of its characters.
  nonisolated static func advance(of font: NSFont) -> CGFloat {
    var character: UniChar = 0x30
    var glyph: CGGlyph = 0
    guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) else { return 0 }
    var size = CGSize.zero
    CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &size, 1)
    return size.width
  }

  /// Whether every font in `fonts` has a glyph of its own for a scalar, one advance wide; remembered per scalar.
  private struct AdvanceChecker {
    let fonts: [NSFont]
    let advances: [CGFloat]
    var known: [UInt32: Bool] = [:]

    init(fonts: [NSFont]) {
      self.fonts = fonts
      advances = fonts.map { RawColumns.advance(of: $0) }
    }

    mutating func isOneAdvance(_ scalar: Unicode.Scalar) -> Bool {
      if let answer = known[scalar.value] { return answer }
      // Combining marks and other characters drawn over or between others are never one advance on their own.
      let properties = scalar.properties
      var answer = !properties.isDefaultIgnorableCodePoint && properties.canonicalCombiningClass == .notReordered
        && ![.nonspacingMark, .spacingMark, .enclosingMark, .format, .control, .surrogate, .privateUse, .unassigned]
          .contains(properties.generalCategory)
      if answer {
        var units = Array(String(scalar).utf16)
        for (font, advance) in zip(fonts, advances) {
          var glyphs = [CGGlyph](repeating: 0, count: units.count)
          guard units.count == 1, CTFontGetGlyphsForCharacters(font, &units, &glyphs, 1), glyphs[0] != 0 else {
            answer = false
            break
          }
          var size = CGSize.zero
          CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &size, 1)
          if abs(size.width - advance) > 0.01 {
            answer = false
            break
          }
        }
      }
      known[scalar.value] = answer
      return answer
    }
  }
}
