import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import Testing

/// The inline HTML a README uses, rendered as GitHub renders it, and the HTML blocks that wrap content in presentational
/// tags. Anything else stays shown as written.
@MainActor @Suite struct InlineHTMLTests {
  let theme = Theme.fallbackDark
  let typography = Typography(metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))

  private func font(of needle: String, in text: NSAttributedString) throws -> NSFont {
    let location = (text.string as NSString).range(of: needle).location
    try #require(location != NSNotFound, "\(needle) is not in \(text.string.debugDescription)")
    return try #require(text.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
  }

  private func attribute(_ key: NSAttributedString.Key, of needle: String, in text: NSAttributedString) -> Any? {
    let location = (text.string as NSString).range(of: needle).location
    guard location != NSNotFound else { return nil }
    return text.attribute(key, at: location, effectiveRange: nil)
  }

  private func color(of needle: String, in text: NSAttributedString) -> NSColor? {
    attribute(.foregroundColor, of: needle, in: text) as? NSColor
  }

  private func paragraphStyle(of needle: String, in text: NSAttributedString) -> NSParagraphStyle? {
    attribute(.paragraphStyle, of: needle, in: text) as? NSParagraphStyle
  }

  private func preview(_ markdown: String) -> Page {
    let page = page(markdown)
    page.ensureLayout(throughY: .infinity)
    return page
  }

  // MARK: Inline tags

  @Test func subscriptAndSuperscriptAreSmallerAndShifted() throws {
    let text = builtText("H<sub>2</sub>O and E = mc<sup>3</sup>.\n")
    #expect(text.string == "H2O and E = mc3.\n")
    let body = try font(of: "H", in: text)
    for (needle, below) in [("2", true), ("3", false)] {
      #expect(try font(of: needle, in: text).pointSize < body.pointSize)
      let offset = try #require(attribute(.baselineOffset, of: needle, in: text) as? CGFloat)
      #expect(below ? offset < 0 : offset > 0, "\(needle): \(offset)")
    }
  }

  @Test func formattingTagsStyleTheirContent() throws {
    let text = builtText(
      "<b>b1</b> <strong>b2</strong> <i>i1</i> <em>i2</em> <s>s1</s> <del>s2</del> <strike>s3</strike> <u>u1</u> "
        + "<ins>u2</ins> <small>sm</small> <mark>mk</mark> <code>cd</code> end\n")
    #expect(text.string.hasPrefix("b1 b2 i1 i2 s1 s2 s3 u1 u2 sm mk "))
    #expect(text.string.hasSuffix(" end\n"))
    for needle in ["b1", "b2"] { #expect(try font(of: needle, in: text).fontDescriptor.symbolicTraits.contains(.bold)) }
    for needle in ["i1", "i2"] { #expect(try font(of: needle, in: text).fontDescriptor.symbolicTraits.contains(.italic)) }
    for needle in ["s1", "s2", "s3"] { #expect(attribute(.strikethroughStyle, of: needle, in: text) != nil, "\(needle)") }
    for needle in ["u1", "u2"] { #expect(attribute(.underlineStyle, of: needle, in: text) != nil, "\(needle)") }
    #expect(try font(of: "sm", in: text).pointSize < font(of: "end", in: text).pointSize)
    #expect((attribute(.backgroundColor, of: "mk", in: text) as? NSColor) == theme.markBackground.nsColor)
    #expect(try font(of: "cd", in: text).isFixedPitch)
    #expect(attribute(.inlineCodeChip, of: "cd", in: text) != nil)
    #expect(attribute(.backgroundColor, of: "end", in: text) == nil)
  }

  @Test func tagNamesAreReadInAnyCase() throws {
    let text = builtText("<B>bold</b> and <Sup>up</SUP>.\n")
    #expect(text.string == "bold and up.\n")
    #expect(try font(of: "bold", in: text).fontDescriptor.symbolicTraits.contains(.bold))
  }

  @Test func formattingNestsInsideMarkdownAndAroundIt() throws {
    let text = builtText("<b>bold *and italic*</b> and **strong <i>italic</i>**\n")
    #expect(text.string == "bold and italic and strong italic\n")
    let traits = try font(of: "and italic", in: text).fontDescriptor.symbolicTraits
    #expect(traits.contains(.bold) && traits.contains(.italic))
    let last = (text.string as NSString).range(of: "italic", options: .backwards).location
    let lastFont = try #require(text.attribute(.font, at: last, effectiveRange: nil) as? NSFont)
    #expect(lastFont.fontDescriptor.symbolicTraits.contains(.bold) && lastFont.fontDescriptor.symbolicTraits.contains(.italic))
  }

  @Test func anchorTagIsALinkThroughThePageLinks() throws {
    let page = preview("See <a href=\"https://example.com/?a=1&amp;b=2\" title=\"t\" target=\"_blank\">the site</a> now.\n")
    #expect(page.storage.string == "See the site now.\n")
    #expect(page.links.map(\.destination) == ["https://example.com/?a=1&b=2"])
    let link = try #require(page.links.first)
    #expect(page.storage.mutableString.substring(with: link.characters) == "the site")
    #expect(color(of: "the site", in: page.storage) == theme.accent.nsColor)
  }

  @Test func anchorWithoutHrefIsItsContent() {
    let page = preview("Before <a name=\"here\">named</a> after.\n")
    #expect(page.storage.string == "Before named after.\n")
    #expect(page.links.isEmpty)
  }

  /// Links never nest, so they stay in page order: a link inside a link is part of the outer one.
  @Test func linksInsideLinksAreNotRecordedTwice() {
    let page = preview("<a href=\"https://a.example\">a <a href=\"https://b.example\">b</a></a> and [x <b>y</b>](https://c.example)\n")
    #expect(page.storage.string == "a b and x y\n")
    #expect(page.links.map(\.destination) == ["https://a.example", "https://c.example"])
  }

  @Test func imageTagShowsItsAltText() throws {
    let text = builtText("Logo: <img src=\"logo.png\" alt=\"The &quot;logo&quot;\" width=\"20\"> and <img src=\"x.png\">.\n")
    #expect(text.string == "Logo: The \"logo\" and .\n")
    #expect(color(of: "The", in: text) == theme.muted.nsColor)
  }

  @Test func breakAndKeyStillRender() {
    #expect(builtText("a<br>b <kbd>K</kbd>\n").string == "a\u{2028}b K\n")
  }

  @Test func inlineCommentsAreHidden() {
    #expect(builtText("an inline <!-- comment --> here\n").string == "an inline here\n")
    #expect(builtText("## Title <!-- omit in toc -->\n").string == "Title \n")
  }

  @Test func aParagraphOfOnlyHiddenTagsTakesNoSpace() {
    #expect(builtText("Before.\n\n<a name=\"x\"></a>\n\nAfter.\n").string == "Before.\nAfter.\n")
  }

  // MARK: Shown as source

  @Test func unclosedAndUnknownTagsShowAsSource() {
    #expect(builtText("a <b>b and more text\n").string == "a <b>b and more text\n")
    #expect(builtText("a </b> c\n").string == "a </b> c\n")
    #expect(builtText("<span style=\"color:red\">span</span>\n").string == "<span style=\"color:red\">span</span>\n")
    #expect(builtText("<b/>x\n").string == "<b/>x\n")
  }

  /// Tags that cross pair only as far as they nest: the outer pair renders, the tag left inside it shows as written, and
  /// nothing after them is swallowed.
  @Test func crossedTagsDoNotSwallowText() throws {
    let text = builtText("<b><i>x</b></i> after\n")
    #expect(text.string == "<i>x</i> after\n")
    #expect(try font(of: "x", in: text).fontDescriptor.symbolicTraits.contains(.bold))
    #expect(try !font(of: "after", in: text).fontDescriptor.symbolicTraits.contains(.bold))
  }

  @Test func tagsPairOnlyWithinTheSameMarkdownSpan() {
    // The `</b>` is inside the emphasis, the `<b>` outside it.
    #expect(builtText("<b>a *b</b>* c\n").string == "<b>a b</b> c\n")
  }

  @Test func deepNestingStaysShownAndDoesNotRecurseWithoutEnd() {
    let markdown = String(repeating: "<b>", count: 500) + "deep" + String(repeating: "</b>", count: 500) + "\n"
    let text = builtText(markdown).string
    #expect(text.contains("deep"))
  }

  // MARK: HTML blocks

  @Test func centredParagraphWrapperShowsItsImageAltCentred() {
    let text = builtText("<p align=\"center\">\n  <img src=\"logo.png\" alt=\"Project logo\" width=\"200\">\n</p>\n")
    #expect(text.string == "Project logo\n")
    #expect(paragraphStyle(of: "Project", in: text)?.alignment == .center)
  }

  @Test func wrapperWithoutAlignmentIsLeftAligned() {
    let text = builtText("<div>\n  Plain text\n  in a div\n</div>\n")
    #expect(text.string == "Plain text in a div\n")
    #expect(paragraphStyle(of: "Plain", in: text)?.alignment != .center)
  }

  @Test func linkedBadgeInADivIsALink() {
    let page = preview(
      "<div align=\"center\">\n<a href=\"https://example.com\"><img src=\"https://img.shields.io/badge/a-b-c\" alt=\"badge\"></a>\n</div>\n")
    #expect(page.storage.string == "badge\n")
    #expect(page.links.map(\.destination) == ["https://example.com"])
  }

  @Test func pictureAndSourceShowTheImageAlt() {
    let text = builtText(
      "<picture>\n  <source media=\"(prefers-color-scheme: dark)\" srcset=\"dark.svg\">\n  <img alt=\"Logo\" src=\"light.svg\">\n</picture>\n")
    #expect(text.string == "Logo\n")
  }

  @Test func headingTagsAreHeadings() throws {
    let text = builtText("<h1 align=\"center\">\nMermaid\n</h1>\n<h3>Small</h3>\n")
    #expect(text.string == "Mermaid\nSmall\n")
    #expect(try font(of: "Mermaid", in: text).pointSize == typography.headingSize(level: 1))
    #expect(try font(of: "Mermaid", in: text).fontDescriptor.symbolicTraits.contains(.bold))
    #expect(paragraphStyle(of: "Mermaid", in: text)?.alignment == .center)
    #expect(try font(of: "Small", in: text).pointSize == typography.headingSize(level: 3))
  }

  @Test func detailsShowTheSummaryBoldAndTheContentBelow() throws {
    let text = builtText(
      "<details>\n<summary>Click to expand</summary>\n\nHidden **Markdown** content.\n\n</details>\n\nAfter.\n")
    #expect(text.string == "Click to expand\nHidden Markdown content.\nAfter.\n")
    #expect(try font(of: "Click", in: text).fontDescriptor.symbolicTraits.contains(.bold))
    #expect(try !font(of: "Hidden", in: text).fontDescriptor.symbolicTraits.contains(.bold))
  }

  @Test func blockCommentsAreHidden() {
    #expect(builtText("<!-- A comment -->\n\nText.\n\n<!--\nmulti\nline\n-->\n").string == "Text.\n")
  }

  @Test func unclosedBlockCommentShowsAsSource() {
    #expect(builtText("Text.\n\n<!--\nnever closed\n").string == "Text.\n<!--\nnever closed\n")
  }

  @Test func breakAndRuleBlocks() {
    let text = builtText("Above.\n\n<br>\n<br/>\n<hr>\n<br>\n\nBelow.\n")
    // The breaks alone make no paragraph; the rule is a rule, drawn as a decoration on a no-break space.
    #expect(text.string == "Above.\n\u{00A0}\nBelow.\n")
    var hasRule = false
    text.enumerateAttribute(.blockDecorations, in: NSRange(location: 0, length: text.length)) { value, _, _ in
      for decoration in (value as? BlockDecorations)?.decorations ?? [] {
        if case .rule = decoration.style { hasRule = true }
      }
    }
    #expect(hasRule)
  }

  @Test func blockTextIsLiteralWithEntitiesDecodedAndSpacesCollapsed() {
    let text = builtText("<p>Fish &amp; chips&nbsp;here, **not bold**,\n   <b>bold</b>&#33;</p>\n")
    #expect(text.string == "Fish & chips\u{00A0}here, **not bold**, bold!\n")
  }

  @Test func blockBreaksSplitLinesWithoutStraySpaces() {
    let text = builtText("<p>\n  one<br>\n  two\n  <br>\n</p>\n")
    #expect(text.string == "one\u{2028}two\n")
  }

  /// A link that wraps a `<div>` stays a link on both sides of it.
  @Test func inlineTagsCarryAcrossBlockWrappers() {
    let page = preview("<p>\n<a href=\"https://depot.example\">\n<div><img alt=\"Depot logo\" src=\"d.svg\"></div>\n<b>Fast builds.</b>\n</a>\n</p>\n")
    #expect(page.storage.string == "Depot logo\nFast builds.\n")
    #expect(page.links.map(\.destination) == ["https://depot.example", "https://depot.example"])
  }

  @Test func unclosedInlineTagInABlockShowsAsSource() {
    #expect(builtText("<p><b>bold</p>\n").string == "<b>bold\n")
  }

  @Test func blocksWithOtherTagsShowAsSource() throws {
    for html in [
      "<table>\n  <tr><td>cell</td></tr>\n</table>", "<script>alert(\"never run\")</script>",
      "<div>\n<span>x</span>\n</div>", "<form><input type=\"text\"></form>", "<!DOCTYPE html>",
    ] {
      let text = builtText(html + "\n")
      #expect(text.string == html + "\n", "\(html)")
      #expect(try font(of: String(html.prefix(4)), in: text).isFixedPitch, "\(html)")
    }
  }

  /// Markdown between a centred `<div>` and its `</div>` is centred, as on GitHub; what follows the `</div>` is not.
  @Test func markdownInsideACentredDivIsCentred() {
    let text = builtText("<div align=\"center\">\n\n[link](https://example.com)\n\n## Title\n\n</div>\n\nAfter.\n")
    #expect(text.string == "link\nTitle\nAfter.\n")
    #expect(paragraphStyle(of: "link", in: text)?.alignment == .center)
    #expect(paragraphStyle(of: "Title", in: text)?.alignment == .center)
    #expect(paragraphStyle(of: "After", in: text)?.alignment != .center)
  }

  /// Only top-level Markdown follows a centred `<div>`: a list and a quote stay as they are.
  @Test func centringLeavesListsAndQuotesAlone() {
    let text = builtText("<div align=\"center\">\n\n- item\n\n> quote\n\n</div>\n")
    #expect(paragraphStyle(of: "item", in: text)?.alignment != .center)
    #expect(paragraphStyle(of: "quote", in: text)?.alignment != .center)
  }

  /// An HTML block shown as source may close a wrapper without the preview knowing it, so it ends the centring.
  @Test func aBlockShownAsSourceEndsTheCentring() {
    let text = builtText("<div align=\"center\">\n\nCentred.\n\n<table><tr><td>x</td></tr></table>\n</div>\n\nAfter.\n")
    #expect(paragraphStyle(of: "Centred", in: text)?.alignment == .center)
    #expect(paragraphStyle(of: "After", in: text)?.alignment != .center)
  }

  /// A centred `<p>` left open ends with its block: the Markdown paragraph after it is a paragraph of its own.
  @Test func anOpenParagraphTagDoesNotCentreWhatFollows() {
    let text = builtText("<p align=\"center\">\nCentred\n\nAfter.\n")
    #expect(paragraphStyle(of: "Centred", in: text)?.alignment == .center)
    #expect(paragraphStyle(of: "After", in: text)?.alignment != .center)
  }

  @Test func htmlBlockLinesAreMapped() {
    let page = preview("<p align=\"center\">\n  <b>Title</b>\n</p>\n\nText.\n")
    #expect(page.storage.string == "Title\nText.\n")
    #expect(page.sourceLine(ofCharacter: 0) == 1)
    #expect(page.sourceLine(ofCharacter: 6) == 5)
  }

  // MARK: Raw view

  @Test func rawViewShowsTheTags() {
    let raw = Page(
      raw: parseMarkdown(Data("<p align=\"center\"><b>x</b></p>\n\nH<sub>2</sub>O\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))
    raw.ensureLayout(throughY: .infinity)
    #expect(raw.storage.string.contains("<p align=\"center\"><b>x</b></p>"))
    #expect(raw.storage.string.contains("H<sub>2</sub>O"))
  }
}
