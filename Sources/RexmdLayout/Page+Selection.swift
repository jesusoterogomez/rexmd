import AppKit

/// How far a selection reaches from the place it is grown from: a character boundary, a word, or a paragraph.
public enum SelectionUnit: Sendable {
  case character, word, paragraph
}

/// The characters whose selected state differs between `old` and `new`: at most two ranges, in page order. A drag that
/// moves only the head changes only the characters between the old and the new head.
public func changedCharacters(from old: NSRange?, to new: NSRange?) -> [NSRange] {
  let a = old.flatMap { $0.length > 0 ? $0 : nil }, b = new.flatMap { $0.length > 0 ? $0 : nil }
  switch (a, b) {
  case (nil, nil): return []
  case (let a?, nil): return [a]
  case (nil, let b?): return [b]
  case (let a?, let b?):
    guard NSIntersectionRange(a, b).length > 0 else { return [a, b].sorted { $0.location < $1.location } }
    var ranges: [NSRange] = []
    let lows = (min(a.location, b.location), max(a.location, b.location))
    if lows.0 < lows.1 { ranges.append(NSRange(location: lows.0, length: lows.1 - lows.0)) }
    let highs = (min(a.upperBound, b.upperBound), max(a.upperBound, b.upperBound))
    if highs.0 < highs.1 { ranges.append(NSRange(location: highs.0, length: highs.1 - highs.0)) }
    return ranges
  }
}

/// Selecting text: hit-testing, growing a selection by words or paragraphs, drawing it, and its text.
extension Page {
  /// The selection's fill: the theme's accent at 30 % over whatever is behind the text.
  private var selectionColor: CGColor {
    CGColor(
      srgbRed: CGFloat(theme.accent.r) / 255, green: CGFloat(theme.accent.g) / 255, blue: CGFloat(theme.accent.b) / 255,
      alpha: 0.3)
  }

  /// The character boundary nearest page position (`x`, `y`). Only laid-out text is looked at: `y` below the laid-out
  /// part is taken as its last line, so this never lays out. On the raw page the boundary is kept out of the line
  /// numbers.
  public func characterIndex(atX x: Double, y: Double) -> Int {
    guard storage.length > 0, laidCharacters > 0 else { return 0 }
    let bottom = isLayoutComplete ? CGFloat(heightPx) : laidOutHeightPx - 1
    let point = CGPoint(x: CGFloat(x) - typography.contentX, y: min(max(CGFloat(y), 0), bottom) - textTop)
    var fraction: CGFloat = 0
    let character = layoutManager.characterIndex(
      for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
    let boundary = min(character + (fraction > 0.5 ? 1 : 0), storage.length)
    return clampedToText(boundary)
  }

  /// The characters `unit` covers at boundary `index`: the boundary itself for `.character`, else the word or the
  /// paragraph (with its newline) holding the character after it.
  public func range(of unit: SelectionUnit, at index: Int) -> NSRange {
    let length = storage.length
    let index = min(max(index, 0), length)
    guard unit != .character, length > 0 else { return NSRange(location: index, length: 0) }
    let character = min(index, length - 1)
    let found =
      unit == .word
      ? storage.doubleClick(at: character)
      : storage.mutableString.paragraphRange(for: NSRange(location: character, length: 0))
    let start = clampedToText(found.location), end = max(start, found.upperBound)
    return NSRange(location: start, length: end - start)
  }

  /// Page rects to redraw after `selection` changed from `old` to `new`: the laid-out lines of the characters whose
  /// state changed. Characters not laid out are not drawn yet, so they need no redraw.
  public func selectionChangeRects(from old: NSRange?, to new: NSRange?) -> [CGRect] {
    changedCharacters(from: old, to: new).compactMap { laidOutRect(of: $0) }
  }

  /// Fills the selected part of `glyphs` line by line, from the selection's first glyph on a line to its last, over
  /// the line's used height. Called between the block decorations and the text, so the text stays on top.
  func drawSelection(in context: CGContext, glyphs: NSRange, origin: CGPoint) {
    guard let selection, selection.length > 0 else { return }
    let shown = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    let characters = NSIntersectionRange(shown, selection)
    guard characters.length > 0 else { return }
    let selected = layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
    var rects: [CGRect] = []
    layoutManager.enumerateLineFragments(forGlyphRange: selected) { [layoutManager, container] _, used, _, line, _ in
      let part = NSIntersectionRange(line, selected)
      guard part.length > 0 else { return }
      var rect = layoutManager.boundingRect(forGlyphRange: part, in: container)
      rect.origin.y = used.minY
      rect.size.height = used.height
      rects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
    }
    context.saveGState()
    context.setFillColor(selectionColor)
    context.fill(rects)
    context.restoreGState()
  }

  /// The text of `range` as plain text, as shown: paragraphs on lines of their own, list bullets and numbers as text,
  /// no images or tables (each is one attachment character, left out), no line numbers on the raw page. Needs no
  /// layout: every character of a selection is built.
  public func plainText(for range: NSRange) -> String {
    let range = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
    guard range.length > 0 else { return "" }
    let text = storage.mutableString
    switch kind {
    case .raw:
      var lines = ""
      var index = firstSpan(endingAfter: range.location)
      while index < spans.count, spans[index].characters.location < range.upperBound {
        let span = spans[index]
        let start = rawTextStart(of: span)
        let part = NSIntersectionRange(
          range, NSRange(location: start, length: max(0, span.characters.upperBound - start)))
        if part.length > 0 { lines += text.substring(with: part) }
        index += 1
      }
      return Self.trimmedTrailingNewlines(lines)
    case .preview:
      // Drawn bullets and task boxes are decorations, not characters: put a character for each in their place.
      var markers: [Int: String] = [:]
      storage.enumerateAttribute(.blockDecorations, in: range) { value, _, _ in
        for decoration in (value as? BlockDecorations)?.decorations ?? [] {
          guard case .listMarker(let marker) = decoration.style, NSLocationInRange(decoration.range.location, range)
          else { continue }
          markers[decoration.range.location] = marker.plainText + " "
        }
      }
      var shown = "", cursor = range.location
      for location in markers.keys.sorted() {
        shown += text.substring(with: NSRange(location: cursor, length: location - cursor)) + markers[location]!
        cursor = location
      }
      shown += text.substring(with: NSRange(location: cursor, length: range.upperBound - cursor))
      return Self.cleanedPlainText(shown)
    }
  }

  /// The source lines of the blocks at the ends of `range`: from the first line of the innermost block holding its
  /// first character to the last line of the innermost block holding its last. `nil` when no block holds them.
  public func sourceLines(for range: NSRange) -> ClosedRange<Int>? {
    guard range.length > 0, let first = innermostSpan(holding: range.location),
      let last = innermostSpan(holding: range.upperBound - 1)
    else { return nil }
    let start = min(first.lines.start, last.lines.start), end = max(first.lines.end, last.lines.end, start)
    return start...end
  }

  /// Shown text tidied for the pasteboard: attachment characters and word joiners left out, line separators as
  /// newlines, a rule's no-break space as nothing, each line's leading tabs (list numbers are set with tabs) dropped,
  /// a number's tab as a space, trailing white space and trailing newlines dropped.
  static func cleanedPlainText(_ shown: String) -> String {
    var text = shown
    text.removeAll { $0 == "\u{FFFC}" || $0 == "\u{2060}" }
    text = text.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ")
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
      var line = Substring(line)
      while line.first == "\t" { line = line.dropFirst() }
      var result = String(line)
      if let tab = result.firstIndex(of: "\t"), result[..<tab].last == ".",
        result[..<result.index(before: tab)].allSatisfy(\.isNumber), result.first?.isNumber == true
      {
        result.replaceSubrange(tab...tab, with: " ")
      }
      while let last = result.last, last == " " || last == "\t" { result.removeLast() }
      return result
    }
    return trimmedTrailingNewlines(lines.joined(separator: "\n"))
  }

  private static func trimmedTrailingNewlines(_ text: String) -> String {
    var text = text
    while text.last == "\n" { text.removeLast() }
    return text
  }

  // MARK: Helpers

  /// On the raw page, `boundary` moved out of a line's number into its text; unchanged on the preview.
  private func clampedToText(_ boundary: Int) -> Int {
    guard kind == .raw, !spans.isEmpty else { return boundary }
    let index = min(firstSpan(endingAfter: boundary), spans.count - 1)
    return max(boundary, rawTextStart(of: spans[index]))
  }

  /// Where a raw line's text starts: after the tab, its number and the tab before the text.
  private func rawTextStart(of span: BlockSpan) -> Int {
    span.characters.location + 2 + String(span.lines.start).utf16.count
  }

  /// The first raw span whose characters end after `character`; `spans.count` when none does. Raw spans are one per
  /// line, in order and contiguous.
  private func firstSpan(endingAfter character: Int) -> Int {
    var low = 0, high = spans.count
    while low < high {
      let middle = (low + high) / 2
      if spans[middle].characters.upperBound <= character { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// The shortest span holding `character`.
  private func innermostSpan(holding character: Int) -> BlockSpan? {
    var best: BlockSpan?
    for span in spans where NSLocationInRange(character, span.characters) {
      if best.map({ span.characters.length < $0.characters.length }) ?? true { best = span }
    }
    return best
  }
}

extension ListMarker {
  /// The character copied in place of the marker.
  var plainText: String {
    switch shape {
    case .disc, .ring, .square: "•"
    case .taskBox(let checked): checked ? "☑" : "☐"
    }
  }
}
