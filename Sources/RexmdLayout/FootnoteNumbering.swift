import RexmdDocument

/// Numbers a document's footnotes.
enum FootnoteNumbering {
  /// Each footnote definition's number, from 1, by label.
  ///
  /// cmark-gfm appends the definitions after every other block, in order of first reference, and drops definitions
  /// nobody references. Numbering the trailing definitions in the order they come is then numbering by first
  /// reference, at the cost of looking at the definitions only.
  static func numbers(for blocks: [Block]) -> [String: Int] {
    var labels: [String] = []
    for block in blocks.reversed() {
      guard case .footnoteDefinition(let label, _) = block.kind else { break }
      labels.append(label)
    }
    var numbers: [String: Int] = [:]
    for label in labels.reversed() where numbers[label] == nil {
      numbers[label] = numbers.count + 1
    }
    return numbers
  }
}
