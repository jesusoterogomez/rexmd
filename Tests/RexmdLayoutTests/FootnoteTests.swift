import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

@MainActor @Suite struct FootnoteTests {
  /// cmark puts definitions in order of first reference, so they are numbered in the order they come, and references
  /// show their definition's number.
  @Test func footnotesAreNumberedByFirstReference() {
    let text = builtText("See[^b] and[^a].\n\n[^a]: A\n\n[^b]: B\n").string
    // The rule above the footnotes is a no-break space on a line of its own; each number hangs in a column of its own.
    #expect(text == "See1 and2.\n\u{00A0}\n\t1.\tB\n\t2.\tA\n")
  }

  /// Every definition's text, wrapped lines included, starts at one x, right of the numbers.
  @Test func definitionTextLinesUpRightOfTheNumbers() {
    let long = String(repeating: "words that wrap ", count: 30)
    let p = page("One[^1] two[^2].\n\n[^1]: Short.\n\n[^2]: \(long)\n")
    let ctx = drawWhole(p)
    let theme = Theme.fallbackDark
    guard let short = columns(of: theme.foreground, in: ctx, rows: rows(ofLine: 3, in: p)),
      let wrapped = columns(of: theme.foreground, in: ctx, rows: rows(ofLine: 5, in: p)),
      let numbers = columns(of: theme.muted, in: ctx, rows: rows(ofLine: 3, in: p))
    else {
      Issue.record("the footnotes were not drawn")
      return
    }
    #expect(abs(short.lowerBound - wrapped.lowerBound) <= 1, "\(short) \(wrapped)")
    #expect(numbers.lowerBound < short.lowerBound)
  }
}
