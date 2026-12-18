import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdTerminal
import Testing

@MainActor @Suite struct RawPageTests {
  let metrics = LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)
  let theme = Theme.fallbackDark

  @Test func rawMapsLinesExactly() {
    let doc = parseMarkdown(Data((1...300).map { "line \($0)" }.joined(separator: "\n").utf8))
    let raw = Page(raw: doc, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))
    raw.ensureLayout(throughY: .infinity)
    #expect(raw.kind == .raw)
    #expect(raw.sourceLine(atY: raw.y(forSourceLine: 150) + 1) == 150)
    #expect(raw.y(forSourceLine: 151) > raw.y(forSourceLine: 150))
  }

  @Test func switchingViewsKeepsThePlace() {
    let md = (1...100).map { "## H\($0)\n\ntext \($0)\n" }.joined(separator: "\n")
    let doc = parseMarkdown(Data(md.utf8))
    let m = LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)
    let preview = Page(preview: doc, theme: .fallbackDark, metrics: m, images: NoImages(), highlights: HighlightStore())
    let raw = Page(raw: doc, theme: .fallbackDark, metrics: m)
    preview.ensureLayout(throughY: .infinity); raw.ensureLayout(throughY: .infinity)
    let line = preview.sourceLine(atY: preview.y(forSourceLine: 201))
    #expect(line == 201)
    #expect(raw.sourceLine(atY: raw.y(forSourceLine: line) + 1) == 201)
  }

  @Test func emptyDocumentIsOnlyBackground() {
    let p = rawPage("")
    #expect(p.isLayoutComplete)
    #expect(p.heightPx >= 1)
    #expect(p.sourceLine(atY: 0) == 1)
    let ctx = drawWhole(p)
    for y in stride(from: 0, to: p.heightPx, by: 7) {
      for x in stride(from: 0, to: 1200, by: 13) {
        #expect(pixel(ctx, x: x, y: y) == theme.background)
      }
    }
  }

  @Test func linesEndWhereTheParserEndsThem() {
    let lf = rawPage("a\nb\n\nc")
    let others = [rawPage("a\r\nb\r\n\r\nc"), rawPage("a\rb\r\rc"), rawPage("a\nb\n\nc\n"), rawPage("a\r\nb\r\n\r\nc\r\n")]
    lf.ensureLayout(throughY: .infinity)
    #expect(parseMarkdown(Data("a\r\nb\r\n\r\nc\r\n".utf8)).lineCount == 4)
    for line in 1...4 {
      #expect(lf.sourceLine(atY: lf.y(forSourceLine: line)) == line)
      if line > 1 { #expect(lf.y(forSourceLine: line) > lf.y(forSourceLine: line - 1)) }
    }
    for p in others {
      p.ensureLayout(throughY: .infinity)
      #expect(p.heightPx == lf.heightPx)
      for line in 1...4 { #expect(p.y(forSourceLine: line) == lf.y(forSourceLine: line)) }
    }
  }

  @Test func tabsAndControlCharactersAreShownOnTheirLine() {
    let written = rawPage("a\u{0C}b\u{2028}c\n\tx\ty\nend"), shown = rawPage("a\u{240C}b c\n    x   y\nend")
    let writtenPixels = drawWhole(written), shownPixels = drawWhole(shown)
    #expect(written.heightPx == shown.heightPx)
    #expect(written.y(forSourceLine: 3) == shown.y(forSourceLine: 3))
    let bytes = shownPixels.bytesPerRow * shownPixels.height
    #expect(memcmp(writtenPixels.data!, shownPixels.data!, bytes) == 0)
  }

  @Test func largeDocumentConstructsQuicklyAndMapsExactlyOnceLaidOut() throws {
    let doc = parseMarkdown(try Data(contentsOf: largeFixture()))
    let clock = ContinuousClock()
    var p: Page!
    let elapsed = clock.measure { p = Page(raw: doc, theme: .fallbackDark, metrics: metrics) }
    #expect(elapsed < timingLimit(.milliseconds(100)))
    #expect(!p.isLayoutComplete)
    p.ensureLayout(throughSourceLine: 25_000)
    let y = p.y(forSourceLine: 25_000)
    #expect(y < Double(p.laidOutHeightPx))
    #expect(p.sourceLine(atY: y) == 25_000)
    while !p.continueLayout(budget: .seconds(10)) {}
    #expect(p.y(forSourceLine: 25_000) == y)
    #expect(p.sourceLine(atY: p.y(forSourceLine: 25_001) - 1) == 25_000)
    #expect(p.sourceLine(atY: p.y(forSourceLine: doc.lineCount) + 1) == doc.lineCount)
  }

  @Test func linesAreColouredByTheBlockHoldingThem() {
    let p = rawPage("---\ntitle: x\n---\n# Heading\nplain\n```\ncode\n```\n> quote\n")
    let ctx = drawWhole(p)
    // The one-digit gutter starts 9 pt in (18 px) and ends by x = 40; text starts right of it, 12 pt (24 px) further
    // on. The line numbers are muted. Anti-aliased edges of foreground text can be exactly `muted`, but no edge of muted
    // text is `foreground`.
    for mutedLine in [2, 9] {
      #expect(columns(of: theme.muted, in: ctx, rows: rows(ofLine: mutedLine, in: p))!.upperBound > 45)
      #expect(columns(of: theme.foreground, in: ctx, rows: rows(ofLine: mutedLine, in: p)) == nil)
    }
    #expect(columns(of: theme.muted, in: ctx, rows: rows(ofLine: 5, in: p))!.lowerBound >= 18)
    #expect(columns(of: theme.accent, in: ctx, rows: rows(ofLine: 4, in: p))!.lowerBound > 45)
    #expect(columns(of: theme.accent, in: ctx, rows: rows(ofLine: 5, in: p)) == nil)
    #expect(columns(of: theme.foreground, in: ctx, rows: rows(ofLine: 5, in: p)) != nil)
    #expect(columns(of: theme.palette[2], in: ctx, rows: rows(ofLine: 7, in: p)) != nil)
    #expect(columns(of: theme.foreground, in: ctx, rows: rows(ofLine: 7, in: p)) == nil)
  }

  @Test func numbersSitRightAlignedInAGutterAndLongLinesWrapBesideIt() {
    let long = "# " + String(repeating: "word ", count: 120)
    let p = rawPage((1...120).map { $0 == 100 ? long : "# H" }.joined(separator: "\n"))
    let ctx = drawWhole(p)
    let line9 = rows(ofLine: 9, in: p), line100 = rows(ofLine: 100, in: p)
    let numbers9 = columns(of: theme.muted, in: ctx, rows: line9)!
    let numbers100 = columns(of: theme.muted, in: ctx, rows: line100)!
    let text9 = columns(of: theme.accent, in: ctx, rows: line9)!
    let text100 = columns(of: theme.accent, in: ctx, rows: line100)!
    #expect(abs(numbers9.upperBound - numbers100.upperBound) <= 3)
    #expect(numbers100.lowerBound < numbers9.lowerBound)
    #expect(numbers100.upperBound < text100.lowerBound)
    #expect(text9.lowerBound == text100.lowerBound)
    // Line 100 wraps onto several rows; only its first row has a number, and every row starts at the text's edge.
    let rowHeight = line9.count
    #expect(line100.count > 2 * rowHeight)
    let continuation = (line100.lowerBound + rowHeight)..<line100.upperBound
    #expect(columns(of: theme.muted, in: ctx, rows: continuation) == nil)
    #expect(abs(columns(of: theme.accent, in: ctx, rows: continuation)!.lowerBound - text9.lowerBound) <= 4)
  }
}
