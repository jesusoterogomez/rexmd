import Foundation
import RexmdDocument
import Testing

@Suite struct AnchorTests {
  func document(_ markdown: String) -> Document { parseMarkdown(Data(markdown.utf8)) }

  @Test func aSlugFindsItsHeadingsFirstLine() {
    let doc = document("# Title\n\ntext\n\n## Getting started\n\nmore\n\n### Usage & options\n")
    #expect(doc.headingLine(forAnchor: "title") == 1)
    #expect(doc.headingLine(forAnchor: "getting-started") == 5)
    #expect(doc.headingLine(forAnchor: "usage--options") == 9)
    #expect(doc.headingLine(forAnchor: "nope") == nil)
  }

  @Test func repeatedHeadingsHaveNumberedSlugs() {
    let doc = document("# A b\n\n# A b\n")
    #expect(doc.headingLine(forAnchor: "a-b") == 1)
    #expect(doc.headingLine(forAnchor: "a-b-1") == 3)
  }

  @Test func caseIsIgnoredWhenNothingMatchesExactly() {
    let doc = document("# Usage\n")
    #expect(doc.headingLine(forAnchor: "Usage") == 1)
  }

  @Test func headingsInsideQuotesAndListsCount() {
    let doc = document("> # Quoted\n\n- item\n\n  ## Inner\n")
    #expect(doc.headingLine(forAnchor: "quoted") == 1)
    #expect(doc.headingLine(forAnchor: "inner") == 5)
  }
}
