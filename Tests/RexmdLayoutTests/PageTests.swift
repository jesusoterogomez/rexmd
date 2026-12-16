import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdTerminal
import Testing

@MainActor @Suite struct PageTests {
  let metrics = LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)

  @Test func heightGrowsWithContent() {
    let short = page("one"), long = page(String(repeating: "para\n\n", count: 200))
    long.ensureLayout(throughY: .infinity)
    #expect(long.heightPx > short.heightPx * 20)
  }

  @Test func narrowerIsTaller() {
    let text = String(repeating: "word ", count: 400)
    let wide = page(text)
    let narrow = Page(
      preview: parseMarkdown(Data(text.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 600, scale: 2, zoom: 1), images: NoImages(), highlights: HighlightStore())
    #expect(narrow.heightPx > wide.heightPx)
  }

  @Test func lineMappingRoundTrips() {
    let p = page("# A\n\nfirst\n\nsecond\n\nthird\n")
    p.ensureLayout(throughY: .infinity)
    let y = p.y(forSourceLine: 5)
    #expect(y > p.y(forSourceLine: 3))
    #expect(p.sourceLine(atY: y + 1) == 5)
  }

  @Test func drawFillsBackground() {
    let p = page("hello")
    let ctx = bitmap(width: 1200, height: 64)
    p.draw(rect: CGRect(x: 0, y: 4000, width: 1200, height: 64), in: ctx)  // far below the text
    #expect(pixel(ctx, x: 10, y: 10) == Theme.fallbackDark.background)
  }

  @Test func largeDocumentFirstLayoutIsBounded() throws {
    let doc = parseMarkdown(try Data(contentsOf: largeFixture()))
    let clock = ContinuousClock()
    var p: Page!
    let elapsed = clock.measure {
      p = Page(preview: doc, theme: .fallbackDark, metrics: metrics, images: NoImages(), highlights: HighlightStore())
      p.ensureLayout(throughY: 2000)
    }
    #expect(elapsed < .milliseconds(100))
    #expect(!p.isLayoutComplete)
    #expect(p.heightPx > 100_000)
  }

  @Test func hugeFiniteLayoutTargetLaysOutEverything() {
    let p = page((1...3000).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
    #expect(!p.isLayoutComplete)
    p.ensureLayout(throughY: Double(CGFloat.greatestFiniteMagnitude))
    #expect(p.isLayoutComplete)
  }

  @Test func hugeFiniteLayoutTargetBuildsBeyondTheBuiltText() {
    // Only `x` is built when the page is made, and it is laid out at once; `y` starts past the first 2,000 lines.
    let p = page("x\n" + String(repeating: "\n", count: 2_500) + "y\n")
    #expect(!p.isLayoutComplete)
    p.ensureLayout(throughY: Double(CGFloat.greatestFiniteMagnitude))
    #expect(p.isLayoutComplete)
  }

  @Test func hugeFinitePositionMapsToALine() {
    let p = page((1...3000).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
    #expect(!p.isLayoutComplete)
    #expect(p.sourceLine(atY: Double(CGFloat.greatestFiniteMagnitude)) <= 5_999)
  }

  @Test func themeDerivation() {
    let t = Theme(
      foreground: RGB(r: 255, g: 255, b: 255), background: RGB(r: 0, g: 0, b: 0),
      palette: Array(repeating: RGB(r: 0, g: 0, b: 255), count: 16))
    #expect(t.isDark)
    #expect(t.accent == RGB(r: 0, g: 0, b: 255))
  }

  @Test func emptyDocumentIsOnlyBackground() {
    let p = page("")
    #expect(p.isLayoutComplete)
    #expect(p.heightPx >= 1)
    let ctx = bitmap(width: 1200, height: p.heightPx)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: p.heightPx), in: ctx)
    for y in stride(from: 0, to: p.heightPx, by: 7) {
      for x in stride(from: 0, to: 1200, by: 13) {
        #expect(pixel(ctx, x: x, y: y) == Theme.fallbackDark.background)
      }
    }
  }

  @Test func continueLayoutFinishesWithTheSameHeightAsFullLayout() {
    let markdown = String(repeating: "## Heading\n\nSome words in a paragraph.\n\n- one\n- two\n\n", count: 300)
    let stepped = page(markdown), full = page(markdown)
    full.ensureLayout(throughY: .infinity)
    while !stepped.continueLayout(budget: .milliseconds(2)) {}
    #expect(stepped.isLayoutComplete)
    #expect(stepped.heightPx == full.heightPx)
    #expect(stepped.y(forSourceLine: 600) == full.y(forSourceLine: 600))
  }

  @Test func estimatesBelowTheLaidOutPartAreConsistent() throws {
    let doc = parseMarkdown(try Data(contentsOf: largeFixture()))
    let p = Page(preview: doc, theme: .fallbackDark, metrics: metrics, images: NoImages(), highlights: HighlightStore())
    #expect(!p.isLayoutComplete)
    #expect(Double(p.laidOutHeightPx) < Double(p.heightPx))
    var previous = -Double.infinity
    for line in Array(stride(from: 1, through: doc.lineCount, by: 97)) + [doc.lineCount] {
      let y = p.y(forSourceLine: line)
      #expect(y >= previous, "y(forSourceLine: \(line)) went up")
      previous = y
    }
    #expect(p.y(forSourceLine: doc.lineCount) <= Double(p.heightPx))
    // Line 3 is laid out, 1,001 is built but not laid out, 30,001 is not built yet.
    #expect(p.y(forSourceLine: 3) < Double(p.laidOutHeightPx))
    for line in [3, 1_001, 30_001] {
      #expect(p.sourceLine(atY: p.y(forSourceLine: line)) == line)
    }
  }

  @Test func ensureLayoutThroughSourceLineMakesItsPositionExact() throws {
    let p = Page(
      preview: parseMarkdown(try Data(contentsOf: largeFixture())), theme: .fallbackDark, metrics: metrics,
      images: NoImages(), highlights: HighlightStore())
    p.ensureLayout(throughSourceLine: 25_000)
    let y = p.y(forSourceLine: 25_000)
    #expect(y < Double(p.laidOutHeightPx))
    while !p.continueLayout(budget: .seconds(10)) {}
    #expect(p.y(forSourceLine: 25_000) == y)
    #expect(Double(p.laidOutHeightPx) == Double(p.heightPx))
  }

  @Test func continueLayoutStaysWithinItsBudget() throws {
    let p = Page(
      preview: parseMarkdown(try Data(contentsOf: largeFixture())), theme: .fallbackDark, metrics: metrics,
      images: NoImages(), highlights: HighlightStore())
    let clock = ContinuousClock()
    // The median and the 90th percentile rather than the slowest call, so one call slowed by other work on the machine
    // does not decide the result.
    let times = (0..<50).map { _ in clock.measure { p.continueLayout(budget: .milliseconds(2)) } }.sorted()
    #expect(times[25] < .milliseconds(2), "median \(times[25])")
    #expect(times[44] < .microseconds(2_500), "90th percentile \(times[44])")
  }

  @Test func codeBlockBackgroundIsDrawnBehindTheCode() {
    let p = page("```\nlet x = 1\n```\n")
    p.ensureLayout(throughY: .infinity)
    let top = Int(p.y(forSourceLine: 1))
    let ctx = bitmap(width: 1200, height: p.heightPx)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: p.heightPx), in: ctx)
    // Just inside the content column's right edge, level with the code line: no glyphs there, only the box.
    let codeY = Int(p.y(forSourceLine: 2)) + 4
    #expect(codeY > top)
    #expect(pixel(ctx, x: 1200 - 56 - 10, y: codeY) == Theme.fallbackDark.codeBackground)
    #expect(pixel(ctx, x: 10, y: codeY) == Theme.fallbackDark.background)
  }
}
