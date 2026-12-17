import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import Testing

@MainActor @Suite struct LinkHitTests {
  let metrics = LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)

  func preview(_ markdown: String) -> Page {
    let page = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark, metrics: metrics, images: NoImages(),
      highlights: HighlightStore())
    page.ensureLayout(throughY: .infinity)
    return page
  }

  /// The page position of the middle of character `index`'s glyph.
  func center(ofCharacter index: Int, in page: Page) -> (x: Double, y: Double) {
    let glyphs = page.layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
    let rect = page.layoutManager.boundingRect(forGlyphRange: glyphs, in: page.container)
    return (Double(rect.midX + page.typography.contentX), Double(rect.midY + page.textTop))
  }

  @Test func linksAreRecordedWithTheirDestinations() {
    let page = preview("See [the guide](guide.md#top) and [site](https://example.com).\n")
    #expect(page.links.map(\.destination) == ["guide.md#top", "https://example.com"])
    let shown = page.storage.mutableString
    #expect(shown.substring(with: page.links[0].characters) == "the guide")
    #expect(shown.substring(with: page.links[1].characters) == "site")
  }

  @Test func theLinkUnderAPositionIsFoundAndNothingElse() throws {
    let page = preview("Before [the guide](guide.md) after.\n\nA second paragraph.\n")
    let link = try #require(page.links.first)
    let inside = center(ofCharacter: link.characters.location + 3, in: page)
    #expect(page.link(atX: inside.x, y: inside.y) == link)
    let before = center(ofCharacter: 1, in: page)
    #expect(page.link(atX: before.x, y: before.y) == nil)
    let after = center(ofCharacter: link.characters.upperBound + 3, in: page)
    #expect(page.link(atX: after.x, y: after.y) == nil)
    // Far right of the line: beside the text, not on it.
    #expect(page.link(atX: 1_150, y: inside.y) == nil)
    // Above the page and in the second paragraph.
    #expect(page.link(atX: inside.x, y: -5) == nil)
    let second = center(ofCharacter: page.storage.mutableString.range(of: "second").location, in: page)
    #expect(page.link(atX: second.x, y: second.y) == nil)
  }

  @Test func aLinkWrappedOverTwoLinesIsFoundOnBoth() throws {
    let words = Array(repeating: "word", count: 150).joined(separator: " ")
    let page = preview("[\(words)](long.md)\n")
    let link = try #require(page.links.first)
    let first = center(ofCharacter: link.characters.location + 1, in: page)
    let last = center(ofCharacter: link.characters.upperBound - 2, in: page)
    #expect(last.y > first.y)
    #expect(page.link(atX: first.x, y: first.y) == link)
    #expect(page.link(atX: last.x, y: last.y) == link)
  }

  @Test func theRawPageHasNoLinks() {
    let page = Page(raw: parseMarkdown(Data("[a](b.md)\n".utf8)), theme: .fallbackDark, metrics: metrics)
    page.ensureLayout(throughY: .infinity)
    #expect(page.links.isEmpty)
    #expect(page.link(atX: 100, y: 100) == nil)
  }

  @Test func hoveringUnderlinesTheLinkAndRedrawsOnlyItsLines() throws {
    let page = preview("Plain text first line.\n\nBefore [the guide](guide.md) after.\n\nLast paragraph.\n")
    let link = try #require(page.links.first)
    let width = 1200, height = page.heightPx
    func render() -> CGContext {
      let context = bitmap(width: width, height: height)
      page.draw(rect: CGRect(x: 0, y: 0, width: width, height: height), in: context)
      return context
    }
    let plain = render()
    page.hoveredLink = link.characters
    let hovered = render()
    // Pixels differ only in the link's lines, and the underline is in the accent colour.
    let rects = page.linkChangeRects(from: nil, to: link.characters)
    let area = try #require(rects.first)
    var changed = 0, accent = 0
    for y in 0..<height {
      for x in 0..<width where pixel(plain, x: x, y: y) != pixel(hovered, x: x, y: y) {
        changed += 1
        #expect(area.contains(CGPoint(x: x, y: y)), "pixel \(x),\(y) changed outside the link's lines")
        if pixel(hovered, x: x, y: y) == Theme.fallbackDark.accent { accent += 1 }
      }
    }
    #expect(changed > 0 && accent > 0, "no underline was drawn")
    #expect(page.linkChangeRects(from: link.characters, to: nil) == rects)
    page.hoveredLink = nil
    #expect(pixel(render(), x: 5, y: 5) == pixel(plain, x: 5, y: 5))
  }
}
