import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import Testing

/// The raw page's tiles in a wide pane cover only the columns its widest line reaches (`RawColumns`, `rawDrawnColumns`).
@MainActor @Suite struct RawColumnsTests {
  let fonts = [
    NSFont.monospacedSystemFont(ofSize: 26, weight: .regular), NSFont.monospacedSystemFont(ofSize: 26, weight: .bold),
  ]

  private func widest(_ text: String) -> CGFloat? {
    RawColumns.widestLine(of: Array(text.utf8), fonts: fonts)
  }

  /// The width of `n` columns.
  private func columns(_ n: Int) -> CGFloat { CGFloat(n) * RawColumns.advance(of: fonts[0]) }

  @Test func boldIsAsWideAsRegular() {
    #expect(RawColumns.advance(of: fonts[0]) == RawColumns.advance(of: fonts[1]))
    #expect(RawColumns.advance(of: fonts[0]) > 10)
  }

  @Test func theWidestLineCountsColumnsWithTabsExpanded() {
    #expect(widest("") == 0)
    #expect(widest("abc\nabcdef\r\nab\rabcd") == columns(6))
    // A tab goes to the next multiple of 4 columns, as `RawBuilder` expands it.
    #expect(widest("a\tb") == columns(5))
    #expect(widest("\t\tx") == columns(9))
    #expect(widest("abcd\tx") == columns(9))
  }

  /// Punctuation, accented letters, Greek and Cyrillic are in the monospaced font, one advance each.
  @Test func charactersOfTheFontCountOneColumn() {
    #expect(widest("“quoted” — café, naïve, Ωμέγα, Привет") == columns(37))
    #expect(widest("a – b\tc") == columns(9))
  }

  /// A line with a character another font draws, a combining mark or a control character's picture is measured as
  /// Core Text lays it out, with an advance to spare.
  @Test func charactersOfOtherWidthsAreMeasured() throws {
    // CJK characters are wider than a column.
    let cjk = try #require(widest("short\n漢字漢字漢字漢字"))
    #expect(cjk > columns(10) && cjk < columns(20))
    let emoji = try #require(widest("emoji 🙂🙂🙂"))
    #expect(emoji > columns(10))
    #expect(try #require(widest("e\u{301}")) >= columns(2))
    #expect(try #require(widest("bell \u{7}")) > columns(6))
    // A short line of plain characters does not count for less than a measured one.
    #expect(widest("漢\n\(String(repeating: "x", count: 40))") == columns(40))
  }

  /// Past `measuredLineLimit` lines to measure, the width is unknown.
  @Test func tooManyLinesToMeasureLeaveTheWidthUnknown() {
    let line = "漢字\n"
    #expect(widest(String(repeating: line, count: RawColumns.measuredLineLimit)) != nil)
    #expect(widest(String(repeating: line, count: RawColumns.measuredLineLimit + 1)) == nil)
  }

  @Test func columnsRunFromTheLeftEdgeThroughTheWidestLine() {
    #expect(rawDrawnColumns(widthPx: 4560, contentX: 18, contentWidth: 4518, textWidth: 1000, endPx: 32) == 0..<1050)
    // Unknown, or wider than the column so that it wraps: the whole width.
    #expect(rawDrawnColumns(widthPx: 4560, contentX: 18, contentWidth: 4518, textWidth: nil, endPx: 32) == 0..<4560)
    #expect(rawDrawnColumns(widthPx: 4560, contentX: 18, contentWidth: 4518, textWidth: 4519, endPx: 32) == 0..<4560)
    // A line that just fits ends inside the page.
    #expect(rawDrawnColumns(widthPx: 4560, contentX: 18, contentWidth: 4518, textWidth: 4518, endPx: 32) == 0..<4560)
  }

  @Test func aRawPageOfShortLinesDrawsInPartOfAWidePane() {
    let doc = parseMarkdown(Data((1...50).map { "# Line \($0)\n\nsome words — and “more”" }.joined(separator: "\n").utf8))
    let page = Page(raw: doc, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: 4560, scale: 2, zoom: 1))
    #expect(page.drawnColumns.lowerBound == 0)
    #expect(page.drawnColumns.count < 1200)
    // Narrower than its text could ever be, the page keeps its whole width.
    let narrow = Page(raw: doc, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: 300, scale: 2, zoom: 1))
    #expect(narrow.drawnColumns == 0..<300)
    let long = Page(
      raw: parseMarkdown(Data(String(repeating: "漢", count: 400).utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 4560, scale: 2, zoom: 1))
    #expect(long.drawnColumns == 0..<4560)
  }

  /// A pass over a 50,000-line document, and measuring the most lines it measures, take little time, as the raw page
  /// is built on the main thread (limits for a debug build; a release build is several times faster).
  @Test func aLargeDocumentIsMeasuredQuickly() {
    let line = "Paragraph 1 opens the section with plain words that wrap across the content column — of the page.\n"
    var start = Date()
    #expect(widest(String(repeating: line, count: 50_000)) == columns(line.count - 1))
    #expect(Date().timeIntervalSince(start) < 0.5, "\(Date().timeIntervalSince(start))")
    start = Date()
    #expect(widest(String(repeating: "▲ a symbol from another font ✕\n", count: RawColumns.measuredLineLimit)) != nil)
    #expect(Date().timeIntervalSince(start) < 0.2, "\(Date().timeIntervalSince(start))")
  }
}
