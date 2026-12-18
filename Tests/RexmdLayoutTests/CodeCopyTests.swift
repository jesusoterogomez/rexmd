import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

/// What the copy button needs from a page: the code block under a point, its box, and its code.
@MainActor @Suite struct CodeCopyTests {
  static let longLine = String(repeating: "abcdefghij", count: 30)

  func preview(_ markdown: String) -> Page {
    let page = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: HighlightStore())
    page.ensureLayout(throughY: .infinity)
    return page
  }

  func text(_ markdown: String, block: Int = 0) -> String? { preview(markdown).codeBlockText(block) }

  /// The page position a little inside block `index`'s box, `down` pixels below its top.
  func inside(_ page: Page, _ index: Int, down: CGFloat = 30) throws -> (x: Double, y: Double) {
    let box = try #require(page.codeBlockBox(index))
    return (Double(box.minX + 40), Double(box.minY + down))
  }

  // MARK: Which block

  @Test func theBlockUnderAPointIsFoundWhetherOrNotItScrolls() throws {
    let page = preview("Intro\n\n```\n\(Self.longLine)\nshort\n```\n\nBetween\n\n```\nfits\n```\n\nEnd")
    #expect(page.codeBoxes.count == 2)
    let wide = try inside(page, 0), narrow = try inside(page, 1, down: 20)
    #expect(page.codeBlock(atX: wide.x, y: wide.y) == 0)
    #expect(page.codeBlock(atX: narrow.x, y: narrow.y) == 1)
    // Only the wide one scrolls sideways.
    #expect(page.scrollableCodeBlock(atX: wide.x, y: wide.y) == 0)
    #expect(page.scrollableCodeBlock(atX: narrow.x, y: narrow.y) == nil)
  }

  @Test func textOutsideABlockIsNoBlock() throws {
    let page = preview("Intro\n\n```\ncode\n```\n\nAfter")
    let box = try #require(page.codeBlockBox(0))
    #expect(page.codeBlock(atX: Double(box.minX + 20), y: Double(box.minY) / 2) == nil)
    #expect(page.codeBlock(atX: Double(box.minX + 20), y: Double(box.maxY + 60)) == nil)
    // Left of the box and past its right edge, level with it.
    #expect(page.codeBlock(atX: Double(box.minX - 8), y: Double(box.midY)) == nil)
    #expect(page.codeBlock(atX: Double(box.maxX + 8), y: Double(box.midY)) == nil)
  }

  @Test func indentedBlocksAreBlocksToo() throws {
    let page = preview("Text\n\n    indented()\n    more()\n\nEnd")
    let point = try inside(page, 0, down: 20)
    #expect(page.codeBlock(atX: point.x, y: point.y) == 0)
  }

  @Test func inlineCodeIsNotABlock() {
    let page = preview("Some `inline` code in a paragraph.")
    #expect(page.codeBoxes.isEmpty)
    #expect(page.codeBlock(atX: 100, y: Double(page.textTop) + 10) == nil)
  }

  @Test func theRawPageHasNoBlocks() {
    let doc = parseMarkdown(Data("```\ncode\n```\n".utf8))
    let raw = Page(raw: doc, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))
    raw.ensureLayout(throughY: .infinity)
    #expect(raw.codeBlock(atX: 100, y: Double(raw.textTop) + 20) == nil)
    #expect(raw.codeBlockText(0) == nil)
  }

  @Test func theBoxStaysWhereItIsWhenTheCodeScrollsSideways() throws {
    let page = preview("```\n\(Self.longLine)\n```\n")
    let before = try #require(page.codeBlockBox(0))
    _ = page.scrollCodeBlock(0, byPx: 200)
    #expect(page.codeBlockBox(0) == before)
    #expect(page.codeBlockBox(1) == nil)
  }

  // MARK: What is copied

  @Test func aFencedBlockCopiesItsCodeOnly() {
    #expect(text("```swift\nlet a = 1\n  let b = 2\n```\n") == "let a = 1\n  let b = 2")
  }

  @Test func anIndentedBlockCopiesItsCodeWithoutTheIndent() {
    #expect(text("Text\n\n    first()\n      second()\n\nEnd") == "first()\n  second()")
  }

  @Test func everyLineIsWholeWhateverIsScrolledOutOfSight() {
    let page = preview("```\n\(Self.longLine)\nshort\n```\n")
    _ = page.scrollCodeBlock(0, byPx: 300)
    #expect(page.codeBlockText(0) == "\(Self.longLine)\nshort")
  }

  @Test func windowsLineEndingsCopyAsNewlines() {
    #expect(text("```\r\none\r\ntwo\r\n```\r\n") == "one\ntwo")
  }

  @Test func aTrailingNewlineIsCopiedOnlyWhenTheCodeEndsWithABlankLine() {
    #expect(text("```\na\nb\n```\n") == "a\nb")
    #expect(text("```\na\nb\n\n```\n") == "a\nb\n")
    #expect(text("```\n\na\n```\n") == "\na")
  }

  @Test func blankLinesInsideAndTabsAreKept() {
    #expect(text("```\na\n\n\tb\n```\n") == "a\n\n\tb")
  }

  @Test func anEmptyBlockCopiesNothing() {
    #expect(text("```\n```\n") == "")
  }

  @Test func eachBlockHasItsOwnCode() {
    let page = preview("```\nfirst\n```\n\ntext\n\n```\nsecond\nline\n```\n")
    #expect(page.codeBlockText(0) == "first")
    #expect(page.codeBlockText(1) == "second\nline")
    #expect(page.codeBlockText(2) == nil)
  }
}
