import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

/// Inline code chips, `<kbd>` keys and `<br>` line breaks in running text.
@MainActor @Suite struct InlineChipTests {
  let theme = Theme.fallbackDark

  // MARK: Chips

  /// Descenders stay inside the chip, clear of its bottom edge.
  @Test func descendersStayInsideTheChip() throws {
    let ctx = drawWhole(page("Run `gjpqy git` now.\n"))
    let chip = try #require(chipRect(in: ctx))
    // Glyph pixels blend the light foreground into the fill, so they are lighter than it; the chip's rounded corners
    // blend the fill into the darker background.
    var lowestGlyphRow = -1
    for y in chip.minY..<ctx.height {
      for x in chip.minX..<chip.maxX where Int(pixel(ctx, x: x, y: y).g) > Int(theme.chipBackground.g) + 16 {
        lowestGlyphRow = y
      }
    }
    #expect(lowestGlyphRow >= 0, "no glyph pixels in the chip")
    #expect(lowestGlyphRow < chip.maxY - 1, "glyphs reach row \(lowestGlyphRow); the chip ends at row \(chip.maxY - 1)")
  }

  /// A chip is as tall on a line with a superscript footnote reference as on a line without one.
  @Test func chipHeightIgnoresTheRestOfTheLine() throws {
    let plain = try #require(chipRect(in: drawWhole(page("Some `code` here.\n"))))
    let cited = try #require(chipRect(in: drawWhole(page("Some `code` here.[^1]\n\n[^1]: Note.\n"))))
    #expect(plain.height == cited.height, "\(plain) \(cited)")
  }

  /// A chip that starts a paragraph starts at the text column, not to the left of it.
  @Test func chipAtTheStartOfAParagraphStaysInTheColumn() throws {
    let chip = try #require(chipRect(in: drawWhole(page("`code` starts this paragraph.\n"))))
    // The content column starts at the 28 pt margin, 56 px at scale 2.
    #expect(chip.minX == 56, "\(chip)")
  }

  /// A table cell starting with inline code is measured as it is drawn, so its text stays on the line it was measured
  /// on rather than wrapping out of sight: the link sits where it sits in a cell without code.
  @Test func tableCellWithACodeChipShowsAllItsText() throws {
    func linkRows(_ cell: String) -> ClosedRange<Int>? {
      rows(of: theme.accent, in: drawWhole(page("| Name | Example |\n| --- | --- |\n| Code | \(cell) |\n")))
    }
    let plain = try #require(linkRows("let x = 1 and a [link](https://example.com)"))
    let chip = try #require(linkRows("`let x = 1` and a [link](https://example.com)"))
    #expect(abs(chip.lowerBound - plain.lowerBound) <= 4 && abs(chip.upperBound - plain.upperBound) <= 4, "\(chip) \(plain)")
  }

  // MARK: Inline HTML

  @Test func breakTagsBreakTheLine() {
    #expect(builtText("a<br>b<br/>c<br />d<BR>e\n").string == "a\u{2028}b\u{2028}c\u{2028}d\u{2028}e\n")
  }

  @Test func kbdShowsItsContentAsAKey() throws {
    let text = builtText("Press <kbd>Ctrl</kbd> or <KBD>C</Kbd>.\n")
    #expect(text.string == "Press Ctrl or C.\n")
    for key in ["Ctrl", "C"] {
      let location = (text.string as NSString).range(of: key).location
      let chip = try #require(text.attribute(.inlineCodeChip, at: location, effectiveRange: nil) as? InlineCodeChip)
      #expect(chip.fill == theme.chipBackground.cgColor)
      #expect(chip.border == theme.border.cgColor)
      let font = try #require(text.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
      #expect(font.isFixedPitch)
    }
  }

  @Test func unbalancedKbdAndOtherTagsShowAsSource() {
    #expect(builtText("a <kbd>b\n").string == "a <kbd>b\n")
    #expect(builtText("a <em>b</em> <span>c</span>\n").string == "a <em>b</em> <span>c</span>\n")
  }

  // MARK: Helpers

  /// The bounding box of the first chip in `ctx`: the first rows, one after another, holding pixels that are exactly the
  /// chip fill. Antialiased edges elsewhere on the page can match the fill by chance, so later rows are left out.
  private func chipRect(in ctx: CGContext) -> PixelBox? {
    guard let first = rows(of: theme.chipBackground, in: ctx)?.lowerBound else { return nil }
    var end = first
    while end < ctx.height, columns(of: theme.chipBackground, in: ctx, rows: end..<(end + 1)) != nil { end += 1 }
    guard let columns = columns(of: theme.chipBackground, in: ctx, rows: first..<end) else { return nil }
    return PixelBox(minX: columns.lowerBound, maxX: columns.upperBound + 1, minY: first, maxY: end)
  }
}

/// A box of whole pixels; `maxX` and `maxY` are one past its last column and row.
private struct PixelBox: Equatable {
  var minX, maxX, minY, maxY: Int
  var height: Int { maxY - minY }
}
