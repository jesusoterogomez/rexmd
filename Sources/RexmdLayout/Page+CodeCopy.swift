import AppKit

/// Code blocks, for the viewer's copy button: which block is under a point, where its box is, and its code.
extension Page {
  /// The code block under page position (`x`, `y`), wide or not, by its number in page order; nil over anything else (and
  /// always on the raw page, which has no boxes). A drawn diagram counts (`isDiagram`): its box is its picture. Only
  /// laid-out text is looked at, so this never lays out.
  public func codeBlock(atX x: Double, y: Double) -> Int? {
    guard !codeBoxes.isEmpty, laidCharacters > 0 else { return nil }
    let point = CGPoint(x: CGFloat(x) - typography.contentX, y: CGFloat(y) - textTop)
    guard point.y >= 0, point.y < laidHeight else { return nil }
    let glyph = layoutManager.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: nil)
    let character = layoutManager.characterIndexForGlyph(at: glyph)
    guard let index = codeBoxIndex(containing: character), let box = codeBoxRect(index),
      box.contains(CGPoint(x: x, y: y))
    else { return nil }
    return index
  }

  /// Code block `index`'s box as a page rect, across its laid-out part; nil when none of it is laid out. The box does not
  /// move when the code scrolls sideways.
  public func codeBlockBox(_ index: Int) -> CGRect? {
    codeBoxes.indices.contains(index) ? codeBoxRect(index) : nil
  }

  /// Code block `index`'s code as the source has it: every line whole, whatever is scrolled out of sight, with no fences,
  /// info string or line numbers, and a final newline only when the code ends with an empty line. Nil for no such block,
  /// and for a diagram.
  public func codeBlockText(_ index: Int) -> String? {
    guard codeBoxes.indices.contains(index), codeBoxes[index].diagram == nil else { return nil }
    if let source = codeBoxes[index].source { return source }
    let shown = codeText(index)
    // Each line of the box ends with a newline, the last one's included; that one is not part of the code.
    return shown.hasSuffix("\n") ? String(shown.dropLast()) : shown
  }
}
