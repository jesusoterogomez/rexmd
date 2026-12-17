import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import Testing

@MainActor @Suite struct SelectionTests {
  let metrics = LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)

  func preview(_ markdown: String) -> Page {
    let page = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark, metrics: metrics, images: NoImages(),
      highlights: HighlightStore())
    page.ensureLayout(throughY: .infinity)
    return page
  }

  func raw(_ markdown: String) -> Page {
    let page = Page(raw: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark, metrics: metrics)
    page.ensureLayout(throughY: .infinity)
    return page
  }

  func range(of text: String, in page: Page) -> NSRange {
    page.storage.mutableString.range(of: text)
  }

  /// The page position of the middle of character `index`'s glyph.
  func center(ofCharacter index: Int, in page: Page) -> (x: Double, y: Double) {
    let glyphs = page.layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
    let rect = page.layoutManager.boundingRect(forGlyphRange: glyphs, in: page.container)
    return (Double(rect.midX + page.typography.contentX), Double(rect.midY + page.textTop))
  }

  @Test func changedCharactersAreOnlyWhatTheHeadCrossed() {
    let old = NSRange(location: 10, length: 20)
    #expect(changedCharacters(from: old, to: NSRange(location: 10, length: 25)) == [NSRange(location: 30, length: 5)])
    #expect(changedCharacters(from: old, to: NSRange(location: 5, length: 25)) == [NSRange(location: 5, length: 5)])
    #expect(changedCharacters(from: old, to: old) == [])
    #expect(changedCharacters(from: nil, to: old) == [old])
    #expect(changedCharacters(from: old, to: nil) == [old])
    #expect(changedCharacters(from: old, to: NSRange(location: 50, length: 5)) == [old, NSRange(location: 50, length: 5)])
    #expect(changedCharacters(from: NSRange(location: 3, length: 0), to: nil) == [])
  }

  @Test func hitTestingFindsTheCharacterUnderThePointer() {
    let page = preview("Hello wonderful world\n\nSecond paragraph here")
    let w = range(of: "wonderful", in: page).location
    let point = center(ofCharacter: w, in: page)
    // Left half of the glyph: the boundary before it; right half: after it.
    #expect(page.characterIndex(atX: point.x - 2, y: point.y) == w)
    #expect(page.characterIndex(atX: point.x + 4, y: point.y) == w + 1)
    let s = range(of: "Second", in: page).location
    let second = center(ofCharacter: s + 2, in: page)
    #expect(page.characterIndex(atX: second.x - 1, y: second.y) == s + 2)
  }

  @Test func rawHitTestingStaysOutOfTheLineNumbers() {
    let page = raw("first line\nsecond line")
    let start = range(of: "second", in: page).location
    let point = center(ofCharacter: start, in: page)
    // Far left, over the gutter: the start of the line's text.
    #expect(page.characterIndex(atX: 0, y: point.y) == start)
  }

  @Test func wordsAndParagraphsGrowFromTheBoundary() {
    let page = preview("Hello wonderful world\n\nSecond paragraph here")
    let w = range(of: "wonderful", in: page)
    #expect(page.range(of: .word, at: w.location + 3) == w)
    #expect(page.range(of: .character, at: w.location + 3) == NSRange(location: w.location + 3, length: 0))
    let paragraph = page.range(of: .paragraph, at: w.location)
    #expect(page.storage.mutableString.substring(with: paragraph) == "Hello wonderful world\n")
  }

  @Test func plainTextIsTheTextAsShown() {
    let page = preview(
      """
      # Title

      Some *emphasis* and `code` here.

      - one
      - two

      1. first
      2. second

      - [x] done

      ```swift
      let x = 1
      let y = 2
      ```
      """)
    let all = NSRange(location: 0, length: page.storage.length)
    let text = page.plainText(for: all)
    #expect(
      text == """
        Title
        Some emphasis and code here.
        • one
        • two
        1. first
        2. second
        ☑ done
        let x = 1
        let y = 2
        """)
    #expect(!text.contains("\u{FFFC}") && !text.contains("\u{2060}"))
  }

  @Test func plainTextLeavesOutTablesAndImages() {
    let page = preview("before\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nafter")
    let text = page.plainText(for: NSRange(location: 0, length: page.storage.length))
    #expect(text.hasPrefix("before\n"))
    #expect(text.hasSuffix("after"))
    #expect(!text.contains("\u{FFFC}"))
  }

  @Test func rawPlainTextHasNoLineNumbers() {
    let page = raw("# Title\n\n- item one\n- item two")
    let start = range(of: "Title", in: page).location
    let end = range(of: "item two", in: page)
    let text = page.plainText(for: NSRange(location: start, length: end.upperBound - start))
    #expect(text == "Title\n\n- item one\n- item two")
  }

  @Test func sourceLinesCoverTheInnermostBlocksAtTheEnds() {
    let page = preview("# Title\n\npara one\nstill one\n\n- a\n- b\n- c\n")
    let one = range(of: "one", in: page)
    #expect(page.sourceLines(for: one) == 3...4)
    let b = range(of: "b", in: page)
    let c = range(of: "c", in: page)
    #expect(page.sourceLines(for: NSRange(location: b.location, length: c.upperBound - b.location)) == 7...8)
    #expect(page.sourceLines(for: NSRange(location: 0, length: 0)) == nil)
  }

  @Test func aDragRedrawsOnlyTheLinesTheHeadCrossed() {
    let page = preview((1...200).map { "Paragraph number \($0)." }.joined(separator: "\n\n"))
    let start = range(of: "Paragraph number 1.", in: page).location
    let to150 = range(of: "Paragraph number 150.", in: page)
    let to151 = range(of: "Paragraph number 151.", in: page)
    let old = NSRange(location: start, length: to150.upperBound - start)
    let new = NSRange(location: start, length: to151.upperBound - start)
    let rects = page.selectionChangeRects(from: old, to: new)
    #expect(rects.count == 1)
    let line = page.laidOutRect(of: to151)!
    // The changed characters start at the end of paragraph 150 and run through paragraph 151: two lines at most.
    #expect(rects[0].height <= line.height * 2 + 1)
    #expect(rects[0].maxY >= line.maxY - 0.5)
  }

  @Test func cleanedPlainTextTidiesTheShownText() {
    #expect(Page.cleanedPlainText("\t1.\tfirst  \n\u{2060}x\u{FFFC}y\u{2028}z\n\u{00A0}\n\n") == "1. first\nxy\nz")
    #expect(Page.cleanedPlainText("key\tvalue") == "key\tvalue")
  }
}
