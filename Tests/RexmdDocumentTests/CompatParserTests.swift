import Foundation
import RexmdDocument
import Testing

/// Parsing cases found by the compatibility corpus (`Tests/Fixtures/compat`).
@Suite struct CompatParserTests {
  private func blocks(_ markdown: String) -> [Block.Kind] {
    parseMarkdown(Data(markdown.utf8)).blocks.map(\.kind)
  }

  private func checks(_ markdown: String) -> [Bool?] {
    guard case .list(_, _, let items)? = blocks(markdown).first else { return [] }
    return items.map(\.checked)
  }

  @Test func aTaskIsTickedByItsOwnBoxNotByAnXLaterOnItsLine() {
    #expect(checks("- [ ] see [x] here\n- [x] done [ ]\n- [X] upper\n- [ ] `[x]`\n") == [false, true, true, false])
  }

  @Test func taskBoxesAreReadInNestedListsAndAfterFrontMatter() {
    let markdown = "---\ntitle: t\n---\n\n1. item\n   - [ ] nested [x]\n   - [x] ticked\n"
    let kinds = blocks(markdown)
    guard case .list(_, _, let outer) = kinds[1], case .list(_, _, let nested) = outer[0].blocks[1].kind else {
      Issue.record("no nested list: \(kinds)")
      return
    }
    #expect(nested.map(\.checked) == [false, true])
  }

  @Test func aTaskBoxAfterATabOrAParenthesisMarkerIsRead() {
    #expect(checks("-\t[ ] tab [x]\n") == [false])
    #expect(checks("1) [ ] paren [x]\n2) [x] ticked\n") == [false, true])
  }

  @Test func imagesNestedPastTheDepthCapKeepTheirText() {
    let markdown = String(repeating: "![", count: 100) + "core" + String(repeating: "](i.png)", count: 100)
    guard case .paragraph(let inlines)? = blocks(markdown).first, case .image(_, let alt)? = inlines.first else {
      Issue.record("not an image: \(blocks(markdown))")
      return
    }
    #expect(alt.contains("core"))
  }

  @Test func codeBlockLinesEndWithNewlinesWhateverTheFileUses() {
    for ending in ["\r\n", "\r"] {
      let markdown = ["```", "one", "two", "```", ""].joined(separator: ending)
      #expect(blocks(markdown) == [.codeBlock(language: nil, text: "one\ntwo")], "\(ending.debugDescription)")
    }
    #expect(blocks("    one\r\n    two\r\n") == [.codeBlock(language: nil, text: "one\ntwo")])
  }

  @Test func tomlFrontMatterIsATableOfItsKeys() {
    let markdown = """
      +++
      title = "TOML front matter"
      # a comment
      tags = [
        "one",
        "two",
      ]

      [params]
      author = "Someone"
      +++

      # Body
      """
    let document = parseMarkdown(Data(markdown.utf8))
    #expect(
      document.blocks.first?.kind == .frontMatter([
        FrontMatterEntry(key: "title", value: "\"TOML front matter\""),
        FrontMatterEntry(key: "tags", value: "[ \"one\", \"two\", ]"),
        FrontMatterEntry(key: "params.author", value: "\"Someone\""),
      ]))
    #expect(document.blocks.first?.lines == LineRange(start: 1, end: 11))
    #expect(document.blocks.dropFirst().first?.kind == .heading(level: 1, content: [.text("Body")], slug: "body"))
  }

  @Test func plusLinesThatAreNotTOMLStayMarkdown() {
    #expect(blocks("+++\nnot toml at all\n+++\n").first == .paragraph([.text("+++"), .softBreak, .text("not toml at all"), .softBreak, .text("+++")]))
  }

  @Test func htmlBlockLinesEndWithNewlinesWhateverTheFileUses() {
    #expect(blocks("<div>\r\none\r\n</div>\r\n") == [.html("<div>\none\n</div>")])
  }
}
