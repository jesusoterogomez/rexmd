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
    let lowest = lowestGlyphRow(in: ctx, chip: chip, lighterThan: theme.chipBackground)
    #expect(lowest >= 0, "no glyph pixels in the chip")
    #expect(lowest < chip.maxY - 1, "glyphs reach row \(lowest); the chip ends at row \(chip.maxY - 1)")
  }

  /// A chip in a table cell, whose text has no line spacing, is as tall as one in a paragraph, and its descenders stay
  /// clear of its bottom edge.
  @Test func chipInATableCellIsAsTallAsInText() throws {
    let inText = try #require(chipRect(in: drawWhole(page("Run `gjpqy` now.\n"))))
    let ctx = drawWhole(page("| Command |\n| --- |\n| `gjpqy` |\n"))
    let inCell = try #require(chipRect(in: ctx))
    #expect(inCell.height == inText.height, "\(inCell) \(inText)")
    let lowest = lowestGlyphRow(in: ctx, chip: inCell, lighterThan: theme.chipBackground)
    #expect(lowest >= 0 && lowest < inCell.maxY - 1, "glyphs reach row \(lowest); the chip ends at row \(inCell.maxY - 1)")
  }

  /// A key's descenders in a table cell stay clear of the key's bottom border: at least one row of fill lies between.
  @Test func keyInATableCellClearsItsBorder() throws {
    let ctx = drawWhole(page("| Key |\n| --- |\n| <kbd>g</kbd> |\n"))
    // The fill's rows, inside the border.
    let fill = try #require(chipRect(in: ctx))
    // The border is lighter than the fill, so count only pixels lighter than the border as glyph.
    let lowest = lowestGlyphRow(in: ctx, chip: fill, lighterThan: theme.border)
    #expect(lowest >= 0 && lowest < fill.maxY - 1, "glyphs reach row \(lowest); the fill ends at row \(fill.maxY - 1)")
  }

  /// Chips on neighbouring lines of a wrapped table cell stay at least 2 px apart, in a body cell and in a header cell.
  @Test func chipsOnNeighbouringLinesOfAWrappedCellStayApart() {
    let chips = Array(repeating: "`gjpqy`", count: 30).joined(separator: " ")
    for (name, markdown, gap) in [
      ("body", "| h |\n| --- |\n| \(chips) |\n", theme.background),
      ("header", "| \(chips) |\n| --- |\n| x |\n", theme.codeBackground),
    ] {
      let ctx = drawWhole(page(markdown))
      // Down a column through the first chip of every line: the cell's text starts at 56 + 1 + 16 px. A row is a gap
      // when it is exactly the cell's own background, and otherwise part of something drawn: a chip and its glyphs.
      let x = 56 + 1 + 16 + 10
      var lines: [Range<Int>] = [], start: Int?, holdsFill = false
      for y in 0...ctx.height {
        let p = y < ctx.height ? pixel(ctx, x: x, y: y) : gap
        if p != gap {
          start = start ?? y
          holdsFill = holdsFill || p == theme.chipBackground
        } else if let first = start {
          // Only runs holding chip fill are chips; the rest are grid lines, the other row and the page around the table.
          if holdsFill { lines.append(first..<y) }
          start = nil
          holdsFill = false
        }
      }
      #expect(lines.count >= 2, "\(name): \(lines)")
      let gaps = zip(lines, lines.dropFirst()).map { $1.lowerBound - $0.upperBound }
      #expect(gaps.allSatisfy { $0 >= 2 }, "\(name): gaps \(gaps) between \(lines)")
    }
  }

  /// Code inside a key is part of the key: drawn at the key's size, once, and the key keeps its gap from the key before.
  @Test func codeInsideAKeyKeepsTheKeySizeAndGap() throws {
    let text = builtText("<kbd>x</kbd><kbd>`y`</kbd>\n")
    let string = text.string as NSString
    #expect(text.string == "\u{2060}x\u{2060}y\n")
    let x = try #require(text.attribute(.font, at: string.range(of: "x").location, effectiveRange: nil) as? NSFont)
    let y = try #require(text.attribute(.font, at: string.range(of: "y").location, effectiveRange: nil) as? NSFont)
    #expect(y.pointSize == x.pointSize)
    // The joiner between the keys carries the padding and the gap: 3 pt and 2 pt at scale 2.
    let kern = text.attribute(.kern, at: string.range(of: "y").location - 1, effectiveRange: nil) as? CGFloat
    #expect(kern == 10)
  }

  /// Keys that touch in the source draw as separate keys, each with its own outline.
  @Test func adjacentKeysDrawSeparately() throws {
    let markdown = "Open <kbd>Cmd</kbd><kbd>Shift</kbd><kbd>P</kbd> now.\n"
    var runs = 0
    let text = builtText(markdown)
    text.enumerateAttribute(.inlineCodeChip, in: NSRange(location: 0, length: text.length)) { value, _, _ in
      if value != nil { runs += 1 }
    }
    #expect(runs == 3)
    // Across the middle of the keys, each key's left and right border is one run of border pixels, within 2 per
    // channel for the edge rasterisation's rounding.
    let ctx = drawWhole(page(markdown))
    let fill = try #require(chipRect(in: ctx))
    let y = (fill.minY + fill.maxY) / 2
    var borderRuns = 0, inRun = false
    for x in 0..<ctx.width {
      let p = pixel(ctx, x: x, y: y), border = theme.border
      let isBorder = [(p.r, border.r), (p.g, border.g), (p.b, border.b)].allSatisfy { abs(Int($0) - Int($1)) <= 2 }
      if isBorder && !inRun { borderRuns += 1 }
      inRun = isBorder
    }
    #expect(borderRuns == 6)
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
    #expect(builtText("a <span>c</span> <abbr>d</abbr>\n").string == "a <span>c</span> <abbr>d</abbr>\n")
  }

  /// Text that only spells a tag, with a backslash or entities, is shown as written.
  @Test func escapedTagsShowAsWritten() {
    #expect(builtText("Escaped \\<br> and &lt;kbd&gt;x&lt;/kbd&gt;.\n").string == "Escaped <br> and <kbd>x</kbd>.\n")
  }

  /// A key wraps whatever lies between its tags, formatting included.
  @Test func kbdAroundFormattingIsOneKey() throws {
    let text = builtText("Press <kbd>**B**</kbd> now.\n")
    #expect(text.string == "Press B now.\n")
    let location = (text.string as NSString).range(of: "B").location
    let chip = try #require(text.attribute(.inlineCodeChip, at: location, effectiveRange: nil) as? InlineCodeChip)
    #expect(chip.border == theme.border.cgColor)
    let font = try #require(text.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
    #expect(font.isFixedPitch && font.fontDescriptor.symbolicTraits.contains(.bold))
  }

  /// `<br>` at the end of a source line breaks the line once: the source line break after it adds no space.
  @Test func breakTagAtTheEndOfASourceLineAddsNoSpace() {
    #expect(builtText("line one<br>\nline two\n").string == "line one\u{2028}line two\n")
  }

  // MARK: Helpers

  /// The lowest row of `ctx`, from `chip`'s top to three rows below it, holding a pixel within `chip`'s columns that is
  /// lighter than `lighterThan`: glyph pixels blend the light foreground in, while the chip's rounded corners blend the
  /// fill into the darker background. Rows further down hold other things, such as a table's border. -1 when there is
  /// none.
  private func lowestGlyphRow(in ctx: CGContext, chip: PixelBox, lighterThan reference: RGB) -> Int {
    var lowest = -1
    for y in chip.minY..<min(ctx.height, chip.maxY + 3) {
      for x in chip.minX..<chip.maxX where Int(pixel(ctx, x: x, y: y).g) > Int(reference.g) + 16 {
        lowest = y
      }
    }
    return lowest
  }

  /// The bounding box of the first chip's fill in `ctx`: the first rows, one after another, holding at least 8 pixels
  /// in a row that are exactly the chip fill. Antialiased edges elsewhere on the page can match the fill by chance, one
  /// pixel at a time, so those are left out.
  private func chipRect(in ctx: CGContext) -> PixelBox? {
    func fillRun(_ y: Int) -> ClosedRange<Int>? {
      var best: ClosedRange<Int>?, start: Int?
      for x in 0...ctx.width {
        if x < ctx.width && pixel(ctx, x: x, y: y) == theme.chipBackground {
          start = start ?? x
        } else if let first = start {
          if x - first >= 8 && (best.map { x - 1 - first > $0.count - 1 } ?? true) { best = first...(x - 1) }
          start = nil
        }
      }
      return best
    }
    guard let first = (0..<ctx.height).first(where: { fillRun($0) != nil }) else { return nil }
    var end = first, minX = Int.max, maxX = Int.min
    while end < ctx.height, let run = fillRun(end) {
      minX = min(minX, run.lowerBound)
      maxX = max(maxX, run.upperBound)
      end += 1
    }
    return PixelBox(minX: minX, maxX: maxX + 1, minY: first, maxY: end)
  }
}

/// A box of whole pixels; `maxX` and `maxY` are one past its last column and row.
private struct PixelBox: Equatable {
  var minX, maxX, minY, maxY: Int
  var height: Int { maxY - minY }
}
