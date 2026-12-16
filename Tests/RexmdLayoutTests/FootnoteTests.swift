import Foundation
import RexmdDocument
@testable import RexmdLayout
import Testing

@MainActor @Suite struct FootnoteTests {
  /// References show numbers in order of first reference; a definition nobody references takes the next number. The
  /// parser drops such definitions, so the blocks are written out here.
  @Test func footnotesAreNumberedByFirstReference() {
    func line(_ n: Int) -> LineRange { LineRange(start: n, end: n) }
    func definition(_ label: String, _ text: String, line n: Int) -> Block {
      Block(kind: .footnoteDefinition(label: label, blocks: [Block(kind: .paragraph([.text(text)]), lines: line(n))]), lines: line(n))
    }
    let reference = Block(
      kind: .paragraph([.text("See"), .footnoteReference("b"), .text(" and"), .footnoteReference("c")]), lines: line(1))
    let blocks = [reference, definition("a", "A", line: 3), definition("b", "B", line: 4), definition("c", "C", line: 5)]
    let typography = Typography(metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))
    var builder = AttributedBuilder(
      blocks: blocks, theme: .fallbackDark, typography: typography, images: NoImages(), highlights: HighlightStore())
    while builder.nextUnitFirstLine != nil { _ = builder.appendNextUnit() }
    // The rule above the footnotes is a no-break space on a line of its own.
    #expect(builder.finishBatch().text.string == "See1 and2\n\u{00A0}\n3. A\n1. B\n2. C\n")
  }
}
