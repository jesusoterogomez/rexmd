import AppKit
import CoreGraphics
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

@MainActor @Suite struct FindTests {
  let metrics = LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)

  func preview(_ markdown: String) -> Page {
    Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark, metrics: metrics, images: NoImages(),
      highlights: HighlightStore())
  }

  func raw(_ markdown: String) -> Page {
    Page(raw: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark, metrics: metrics)
  }

  /// Searches the whole page for `query`, in as many steps as the budget needs, and returns its matches' text.
  @discardableResult func search(_ page: Page, _ query: String, caseSensitive: Bool = false) -> [String] {
    page.startFind(query: query, caseSensitive: caseSensitive)
    page.ensureLayout(throughY: .infinity)
    while !page.isFindComplete { _ = page.continueFind(budget: .milliseconds(1)) }
    let text = page.storage.mutableString
    return (0..<page.findMatchCount).map { text.substring(with: page.findMatch($0)) }
  }

  @Test func theQueryMatchesEveryOccurrenceInTheText() {
    let page = preview("The cat sat.\n\nA Cat and a cat.\n\n- another cat\n")
    #expect(search(page, "cat") == ["cat", "Cat", "cat", "cat"])
    #expect(page.findMatchCount == 4)
  }

  @Test func caseSensitivityIsTheCallersChoice() {
    let page = preview("Swift swift SWIFT\n")
    #expect(search(page, "swift") == ["Swift", "swift", "SWIFT"])
    #expect(search(page, "swift", caseSensitive: true) == ["swift"])
    #expect(search(page, "Swift", caseSensitive: true) == ["Swift"])
  }

  /// The preview is searched as it is laid out: a heading's `#` and emphasis marks are not text there.
  @Test func thePreviewIsSearchedAsShownAndTheRawPageAsWritten() {
    let source = "# Title\n\nSome **bold** words and `code`.\n"
    #expect(search(preview(source), "bold") == ["bold"])
    #expect(search(preview(source), "**").isEmpty)
    #expect(search(preview(source), "# ").isEmpty)
    #expect(search(raw(source), "**") == ["**", "**"])
    #expect(search(raw(source), "# ") == ["# "])
  }

  /// A raw line starts with its number and tabs, which are not the document's text.
  @Test func rawLineNumbersAreNotMatched() {
    let lines = (1...30).map { "line \($0) has the number" }.joined(separator: "\n")
    let page = raw(lines)
    // `12` is in the text of line 12 only, though numbers 12 and others run through the gutter.
    #expect(search(page, "12") == ["12"])
    // Every `1` in the lines' text, and none in the numbers: line 11 holds two.
    #expect(search(page, "1").count == (1...30).reduce(0) { $0 + String($1).filter { $0 == "1" }.count })
    let first = page.findMatch(0)
    #expect(page.sourceLine(ofCharacter: first.location) == 1)
  }

  @Test func matchesDoNotCrossLines() {
    let page = raw("ab\ncd\n")
    #expect(search(page, "b\nc").isEmpty)
    #expect(search(page, "bc").isEmpty)
  }

  @Test func theNextMatchIsFoundFromAPosition() {
    let page = preview("one two one two one\n")
    search(page, "one")
    let starts = (0..<page.findMatchCount).map { page.findMatch($0).location }
    #expect(starts.count == 3)
    #expect(page.firstFindMatch(atOrAfter: 0) == 0)
    #expect(page.firstFindMatch(atOrAfter: starts[1]) == 1)
    #expect(page.firstFindMatch(atOrAfter: starts[1] + 1) == 2)
    #expect(page.firstFindMatch(atOrAfter: starts[2] + 1) == nil)
    #expect(page.lastFindMatch(before: starts[2]) == 1)
    #expect(page.lastFindMatch(before: starts[0]) == nil)
    #expect(page.lastFindMatch(before: starts[2] + 1) == 2)
  }

  /// A page of more than the 2,000 lines built at the start is searched as the rest is built, in steps, and the matches
  /// are those of a search of the whole text; a match across the edge of the text built so far is found.
  @Test func aLongPageIsSearchedInStepsAsItIsBuilt() {
    let source = (1...3_000).map { "paragraph \($0) mentions needle\n" }.joined(separator: "\n")
    let page = preview(source)
    #expect(!page.isFullyBuilt)
    page.startFind(query: "needle", caseSensitive: false)
    var steps = 0
    var sawIncomplete = false
    while !page.isFindComplete {
      _ = page.continueFind(budget: .microseconds(200))
      if !page.isFindComplete { sawIncomplete = true }
      // Building goes on meanwhile, as the layout scheduler does it.
      page.continueLayout(budget: .milliseconds(2))
      steps += 1
      #expect(steps < 100_000)
    }
    #expect(sawIncomplete)
    #expect(page.findMatchCount == 3_000)
    let starts = (0..<page.findMatchCount).map { page.findMatch($0).location }
    #expect(starts == starts.sorted() && Set(starts).count == starts.count)
  }

  /// A step copies the built text only a little ahead of where it searched to, never the whole of a large page at once.
  @Test func aSearchStepCopiesOnlyAheadOfItsSearch() throws {
    let page = preview(try String(contentsOf: largeFixture(), encoding: .utf8))
    while page.storage.length <= 8 * Page.findWindow, !page.continueBuilding(budget: .milliseconds(5)) {}
    #expect(page.storage.length > 8 * Page.findWindow)
    page.startFind(query: "zzzzqqqq", caseSensitive: false)
    _ = page.continueFind(budget: .zero)
    // A step with no time left still searches one window, and copies two.
    #expect(page.find.text.length == 2 * Page.findWindow)
    var steps = 0
    while page.find.reached < page.storage.length {
      _ = page.continueFind(budget: .microseconds(100))
      #expect(page.find.text.length <= page.find.cursor + 2 * Page.findWindow)
      steps += 1
      #expect(steps < 100_000)
    }
    #expect(page.find.text.length == page.storage.length)
  }

  /// Many matches changing at once are redrawn a band at a time, so a stretch of page without any keeps its tiles.
  @Test func manyChangedMatchesLeaveTheStretchesBetweenThemAlone() {
    let cluster = String(repeating: "needle needle needle needle\n\n", count: 30)
    let filler = String(repeating: "Plain words go here, and here, and here again.\n\n", count: 400)
    let page = preview(cluster + filler + cluster)
    search(page, "needle")
    #expect(page.findMatchCount == 240)
    let text = page.storage.mutableString
    let gap = page.laidOutRect(of: text.range(of: "Plain words", options: [], range: NSRange(location: text.length / 2, length: 100)))!
    let rects = page.startFind(query: "x", caseSensitive: false)
    #expect(!rects.isEmpty)
    #expect(!rects.contains { $0.intersects(gap) })
    // Every old match is in a rect to redraw.
    let unionOfRects = rects.reduce(CGRect.null) { $0.union($1) }
    #expect(unionOfRects.minY <= page.laidOutRect(of: text.range(of: "needle"))!.minY)
    let lastNeedle = text.range(of: "needle", options: .backwards)
    #expect(rects.contains { $0.contains(page.laidOutRect(of: lastNeedle)!) })
  }

  @Test func queriesAreRestartedAndCleared() {
    let page = preview("alpha beta alpha\n")
    search(page, "alpha")
    #expect(page.findMatchCount == 2)
    page.startFind(query: "beta", caseSensitive: false)
    #expect(page.findMatchCount == 0 && page.findCurrentIndex == nil)
    _ = page.clearFind()
    #expect(page.findMatchCount == 0 && !page.isFindComplete)
    // A search can start again after being cleared.
    #expect(search(page, "beta") == ["beta"])
  }

  @Test func sourceLinesMapToCharactersAndBack() {
    let page = preview("# Heading\n\nfirst paragraph\nsecond line of it\n\nlast paragraph\n")
    page.ensureLayout(throughY: .infinity)
    let text = page.storage.mutableString
    let last = text.range(of: "last paragraph").location
    #expect(page.sourceLine(ofCharacter: last) == 6)
    #expect(page.sourceLine(ofCharacter: text.range(of: "Heading").location) == 1)
    // A line past the text maps to the end of a page that is built; a line inside a block, to inside the block.
    #expect(page.character(atSourceLine: 99) == page.builtCharacters)
    let second = page.character(atSourceLine: 4)
    #expect(second.map { $0 > text.range(of: "first paragraph").location && $0 < last } == true)
    let raw = raw("a\nb\nc\n")
    raw.ensureLayout(throughY: .infinity)
    #expect(raw.sourceLine(ofCharacter: raw.storage.mutableString.range(of: "c").location) == 3)
  }

  // MARK: Drawing

  /// The bounding box of the pixels that differ between two bitmaps of the same size; nil when they are alike.
  func differences(_ a: CGContext, _ b: CGContext) -> (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
    var xs: ClosedRange<Int>?, ys: ClosedRange<Int>?
    for y in 0..<a.height {
      for x in 0..<a.width where pixel(a, x: x, y: y) != pixel(b, x: x, y: y) {
        xs = xs.map { min($0.lowerBound, x)...max($0.upperBound, x) } ?? x...x
        ys = ys.map { min($0.lowerBound, y)...max($0.upperBound, y) } ?? y...y
      }
    }
    guard let xs, let ys else { return nil }
    return (xs, ys)
  }

  /// Matches are drawn behind the text and only where they are; the current one differently.
  @Test func matchesAreDrawnWhereTheyAreAndTheCurrentOneDifferently() {
    for build in [{ self.preview($0) }, { self.raw($0) }] {
      let page = build("first line\n\nsecond has needle in it\n\nthird line\n")
      page.ensureLayout(throughY: .infinity)
      let plain = drawWhole(page)
      search(page, "needle")
      let highlighted = drawWhole(page)
      let box = differences(plain, highlighted)
      #expect(box != nil)
      let rect = page.laidOutRect(of: page.findMatch(0))!
      if let box {
        // Within the match's line, and only as wide as the match is.
        #expect(Double(box.y.lowerBound) >= rect.minY - 2 && Double(box.y.upperBound) <= rect.maxY + 2)
        #expect(box.x.count < 400)
      }
      _ = page.setCurrentFindMatch(0)
      let current = drawWhole(page)
      #expect(differences(highlighted, current) != nil)
      // Cleared, the page is as it was.
      _ = page.clearFind()
      #expect(differences(plain, drawWhole(page)) == nil)
    }
  }

  @Test func changedRectsCoverTheLinesWhoseDrawingChanges() {
    let page = preview("one needle\n\ntwo\n\nthree needle\n")
    page.ensureLayout(throughY: .infinity)
    page.startFind(query: "needle", caseSensitive: false)
    var rects: [CGRect] = []
    while !page.isFindComplete { rects += page.continueFind(budget: .milliseconds(5)) }
    #expect(rects.count == 2)
    #expect(rects.allSatisfy { $0.width > 0 && $0.height > 0 })
    // Making one current changes its line, and the one that was current.
    #expect(page.setCurrentFindMatch(0).count == 1)
    #expect(page.setCurrentFindMatch(1).count == 2)
    #expect(page.setCurrentFindMatch(1).isEmpty)
    // Clearing redraws the lines of the matches.
    #expect(!page.clearFind().isEmpty)
  }

  /// A match in a code block scrolled out of view scrolls the block sideways until it shows; one already showing leaves
  /// the block where it is.
  @Test func aMatchInAWideCodeLineScrollsTheBlockSideways() {
    let long = String(repeating: "abcdefghij", count: 40)
    let page = preview("```\nshort needle\n\(long) tail-needle\n```\n")
    page.ensureLayout(throughY: .infinity)
    search(page, "needle")
    #expect(page.findMatchCount == 2)
    #expect(page.revealFindMatchSideways(0) == nil)
    #expect(page.codeBlockOffsetPx(0) == 0)
    let result = page.revealFindMatchSideways(1)
    #expect(result?.block == 0 && result?.rects.isEmpty == false)
    let scrolled = page.codeBlockOffsetPx(0)
    #expect(scrolled > 0)
    // Now showing: nothing more to do.
    #expect(page.revealFindMatchSideways(1) == nil)
    // Back to the first line's match: the block scrolls back, to put the match a little in from the left edge.
    #expect(page.revealFindMatchSideways(0)?.block == 0)
    #expect(page.codeBlockOffsetPx(0) < scrolled)
    #expect(page.revealFindMatchSideways(0) == nil)
  }
}
