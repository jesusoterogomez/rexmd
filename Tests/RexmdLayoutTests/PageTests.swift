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

  /// Laying out the whole of large.md in one go, as the viewer's `G` does. Timed by the thread's CPU time, see
  /// `threadCPUTime(of:)`.
  @Test func wholeLargeDocumentLaysOutInUnderTwoSeconds() throws {
    let p = Page(
      preview: parseMarkdown(try Data(contentsOf: largeFixture())), theme: .fallbackDark, metrics: metrics,
      images: NoImages(), highlights: HighlightStore())
    let elapsed = threadCPUTime { p.ensureLayout(throughY: .infinity) }
    #expect(p.isLayoutComplete)
    #expect(elapsed < .seconds(2), "\(elapsed)")
  }

  /// Every `continueLayout(budget:)` call from the first to the end of large.md stays near its budget however deep
  /// layout has got, and laying out in steps costs little more than laying out in one go. The median and the 90th
  /// percentile are wall-clock times, as the viewer feels them; the slowest call and the totals are the thread's CPU
  /// time, see `threadCPUTime(of:)`.
  @Test func continueLayoutStaysNearItsBudgetToTheEndOfALargeDocument() throws {
    let doc = parseMarkdown(try Data(contentsOf: largeFixture()))
    let clock = ContinuousClock()
    // The page laid out in one go is let go before stepping starts, so the stepped page is the only one in memory, as
    // in the viewer.
    var inOneGo = Duration.zero, wholeHeight = 0
    autoreleasepool {
      let whole = Page(
        preview: doc, theme: .fallbackDark, metrics: metrics, images: NoImages(), highlights: HighlightStore())
      inOneGo = threadCPUTime { whole.ensureLayout(throughY: .infinity) }
      wholeHeight = whole.heightPx
    }
    let p = Page(preview: doc, theme: .fallbackDark, metrics: metrics, images: NoImages(), highlights: HighlightStore())
    var times: [Duration] = [], cpuTimes: [Duration] = []
    var isComplete = false
    while !isComplete {
      var time = Duration.zero
      let cpuTime = threadCPUTime { time = clock.measure { isComplete = p.continueLayout(budget: .microseconds(1_500)) } }
      times.append(time)
      cpuTimes.append(cpuTime)
    }
    let sorted = times.sorted()
    let total = cpuTimes.reduce(Duration.zero, +), slowest = cpuTimes.max() ?? .zero
    let summary = "\(times.count) calls, \(total) in all against \(inOneGo) in one go"
    #expect(sorted[sorted.count / 2] < .milliseconds(2), "median \(sorted[sorted.count / 2]); \(summary)")
    #expect(sorted[sorted.count * 9 / 10] < .milliseconds(3), "90th percentile \(sorted[sorted.count * 9 / 10]); \(summary)")
    #expect(slowest < .milliseconds(15), "slowest \(slowest); \(summary)")
    #expect(total < inOneGo * 1.5, "\(summary)")
    #expect(p.heightPx == wholeHeight)
  }

  /// NSAttributedString keeps every distinct attribute dictionary of the process in one hash table. Values that are
  /// not equal but hash alike, as bridged arrays do (an array's hash is its count), make each new run walk every
  /// earlier one, and building goes quadratic in the number of decorated blocks and chips.
  @Test func distinctAttributeValuesHashApart() {
    let items = (1...400).map { "- Item \($0) with `code` and <kbd>K</kbd>\n" }.joined()
    let text = builtText(items + "\n> - Quoted\n> - list\n\n```\ncode\n```\n\nText[^1]\n\n[^1]: A note.\n")
    var values: [String: [NSObject]] = [:]
    text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
      for (key, value) in attributes {
        if let object = value as AnyObject as? NSObject { values[key.rawValue, default: []].append(object) }
      }
    }
    for key in ["rexmd.blockDecorations", "rexmd.inlineCodeChip"] {
      #expect(NSSet(array: values[key] ?? []).count >= 400, "\(key): too few values to judge")
    }
    for (key, objects) in values {
      let distinct = NSSet(array: objects).count, hashes = Set(objects.map(\.hash)).count
      guard distinct >= 100 else { continue }
      #expect(hashes * 10 >= distinct * 9, "\(key): \(distinct) distinct values share \(hashes) hashes")
    }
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

/// The CPU time the calling thread spends in `body`. Unlike wall-clock time, it leaves out time the thread spent waiting
/// for a core, which on a loaded machine adds up to a scheduler time slice, about 10 ms, to any call.
private func threadCPUTime(of body: () -> Void) -> Duration {
  let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
  body()
  return .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
}
