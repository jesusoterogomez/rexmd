extension Document {
  /// The first source line of the heading whose GitHub-style slug is `anchor`, or nil when no heading has it. An exact
  /// match wins; otherwise the match ignores case, as a link written `#Usage` reaches the heading slugged `usage`.
  public func headingLine(forAnchor anchor: String) -> Int? {
    var exact: Int?, folded: Int?
    let lowered = anchor.lowercased()
    func visit(_ blocks: [Block]) {
      for block in blocks where exact == nil {
        switch block.kind {
        case .heading(_, _, let slug):
          if slug == anchor { exact = block.lines.start } else if folded == nil, slug.lowercased() == lowered {
            folded = block.lines.start
          }
        case .blockQuote(let inner), .alert(_, let inner), .footnoteDefinition(_, let inner):
          visit(inner)
        case .list(_, _, let items):
          for item in items { visit(item.blocks) }
        case .paragraph, .codeBlock, .table, .thematicBreak, .frontMatter, .html:
          break
        }
      }
    }
    visit(blocks)
    return exact ?? folded
  }
}
