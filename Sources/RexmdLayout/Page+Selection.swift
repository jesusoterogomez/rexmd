import AppKit

/// How far a selection reaches from the place it is grown from: a character boundary, a word, or a paragraph.
public enum SelectionUnit: Sendable {
  case character, word, paragraph
}

/// A keyboard move of a selection's focus, as macOS text views move it.
public enum SelectionStep: Equatable, Sendable {
  /// Shift-Left and Shift-Right.
  case characterBackward, characterForward
  /// Shift-Option-Left and Shift-Option-Right.
  case wordBackward, wordForward
  /// Shift-Up and Shift-Down: the line above or below, keeping the horizontal position.
  case lineUp, lineDown
  /// Shift-Option-Up and Shift-Option-Down: the start of the paragraph, or the end.
  case paragraphStart, paragraphEnd
  /// Shift-Cmd-Left and Shift-Cmd-Right.
  case lineStart, lineEnd
  /// Shift-Cmd-Up and Shift-Cmd-Down.
  case documentStart, documentEnd

  public var isVertical: Bool { self == .lineUp || self == .lineDown }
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

/// Selecting text: hit-testing, growing and moving a selection, drawing it, and its text.
///
/// A selection is held in character boundaries. `Page.documentEnd` stands for the end of the document, built or not,
/// so select-all and Shift-Cmd-Down need no layout; drawing and copying clamp it to the text there is.
extension Page {
  /// The boundary at the end of the document, however much of it is built.
  public static let documentEnd = Int.max / 4

  /// The characters built so far; the selection can reach past them only by `documentEnd`.
  public var builtCharacters: Int { storage.length }

  /// The selection's fill: the theme's accent at 30 % over whatever is behind the text.
  private var selectionColor: CGColor {
    CGColor(
      srgbRed: CGFloat(theme.accent.r) / 255, green: CGFloat(theme.accent.g) / 255, blue: CGFloat(theme.accent.b) / 255,
      alpha: 0.3)
  }

  /// The character boundary nearest page position (`x`, `y`). Only laid-out text is looked at: `y` below the laid-out
  /// part is taken as its last line, so this never lays out. On the raw page the boundary is kept out of the line
  /// numbers. On a code line the boundary is the one shown at `x`, with the block scrolled sideways.
  public func characterIndex(atX x: Double, y: Double) -> Int {
    guard storage.length > 0, laidCharacters > 0 else { return 0 }
    let bottom = isLayoutComplete ? CGFloat(heightPx) : laidOutHeightPx - 1
    let point = CGPoint(x: CGFloat(x) - typography.contentX, y: min(max(CGFloat(y), 0), bottom) - textTop)
    var fraction: CGFloat = 0
    let character = layoutManager.characterIndex(
      for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
    if let box = codeBoxIndex(containing: min(character, storage.length - 1)) {
      return codeBoundary(atX: point.x, onLineOf: min(character, storage.length - 1), box: box)
    }
    // Past the middle of a glyph is the boundary after it, except after a line's break, which would be the next line:
    // on an empty line (a raw page has many) the break is all the line has.
    let isBreak = character < storage.length && Self.isLineBreak(storage.mutableString.character(at: character))
    let boundary = min(character + (fraction > 0.5 && !isBreak ? 1 : 0), storage.length)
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

  /// The first boundary of the document's text: 0, or the start of the first line's text on the raw page.
  public var documentStart: Int { clampedToText(0) }

  /// The page position of the top and bottom of the line holding boundary `index`, or nil when it is not laid out.
  public func lineExtent(at index: Int) -> (top: Double, bottom: Double)? {
    guard let line = lineRect(at: index) else { return nil }
    return (Double(textTop + line.minY), Double(textTop + line.maxY))
  }

  /// Where `step` moves boundary `index`. `goalX`, a page x, is the horizontal position vertical moves keep: pass the
  /// value the previous vertical move left (nil after any other move) and keep what this one leaves.
  ///
  /// Line moves look at laid-out text and lay out at most a few lines further down; a boundary past the laid-out text
  /// does not move by line. `.documentEnd` returns `Page.documentEnd` without building anything.
  public func moved(_ index: Int, by step: SelectionStep, goalX: inout Double?) -> Int {
    if !step.isVertical { goalX = nil }
    let length = storage.length
    let index = min(max(index, 0), index >= Self.documentEnd ? Self.documentEnd : length)
    let text = storage.mutableString
    switch step {
    case .documentStart: return documentStart
    case .documentEnd: return Self.documentEnd
    case .characterBackward:
      let from = min(index, length)
      guard from > 0 else { return documentStart }
      return clampedBackward(text.rangeOfComposedCharacterSequence(at: from - 1).location)
    case .characterForward:
      guard index < length else { return index }
      return clampedToText(text.rangeOfComposedCharacterSequence(at: index).upperBound)
    case .wordBackward:
      let from = min(index, length)
      guard from > 0 else { return documentStart }
      return clampedBackward(storage.nextWord(from: from, forward: false))
    case .wordForward:
      guard index < length else { return index }
      return clampedToText(storage.nextWord(from: index, forward: true))
    case .paragraphStart:
      let from = min(index, length)
      guard from > 0 else { return documentStart }
      let paragraph = text.paragraphRange(for: NSRange(location: from, length: 0))
      let start = clampedToText(paragraph.location)
      if from > start { return start }
      guard paragraph.location > 0 else { return start }
      return clampedToText(text.paragraphRange(for: NSRange(location: paragraph.location - 1, length: 0)).location)
    case .paragraphEnd:
      guard index < length else { return index }
      let paragraph = text.paragraphRange(for: NSRange(location: index, length: 0))
      let end = contentEnd(of: paragraph)
      if index < end { return end }
      guard paragraph.upperBound < length else { return length }
      return contentEnd(of: text.paragraphRange(for: NSRange(location: paragraph.upperBound, length: 0)))
    case .lineStart, .lineEnd:
      guard index < laidCharacters || (index == length && length > 0 && isLayoutComplete) else { return index }
      let glyph = layoutManager.glyphIndexForCharacter(at: min(index, length - 1))
      var glyphs = NSRange()
      _ = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs, withoutAdditionalLayout: true)
      let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      return step == .lineStart ? clampedToText(characters.location) : contentEnd(of: characters)
    case .lineUp, .lineDown:
      guard let line = lineRect(at: index) else { return index }
      let x = goalX ?? Double(typography.contentX + caretX(at: min(index, length)))
      goalX = x
      let y = step == .lineUp ? line.minY - 1 : line.maxY + 1
      if step == .lineUp, y < 0 { return documentStart }
      let pageY = Double(textTop + y)
      if step == .lineDown {
        ensureLayout(throughY: pageY + Double(line.height) * 3)
        // Down from the last line goes to the end of the text.
        if isLayoutComplete, line == lineRect(at: length) { return length }
      }
      return characterIndex(atX: x, y: pageY)
    }
  }

  /// Page rects to redraw after `selection` changed from `old` to `new`: the laid-out lines of the characters whose
  /// state changed. Characters not laid out are not drawn yet, so they need no redraw.
  public func selectionChangeRects(from old: NSRange?, to new: NSRange?) -> [CGRect] {
    changedCharacters(from: old.map(clamped), to: new.map(clamped)).compactMap { laidOutRect(of: $0) }
  }

  /// The rects the selection fills among `glyphs`, from the text container's origin: on each line, from its first
  /// selected glyph to its last, over the line's used height. A line's trailing newline and the white space before it
  /// are not filled, nor the tabs a list number starts with, nor a raw line's number; a blank line inside the selection
  /// gets a mark about a space wide, so the selection reads as one.
  func selectionRects(in glyphs: NSRange) -> [CGRect] {
    guard let selection = selection.map(clamped), selection.length > 0 else { return [] }
    return highlightRects(of: selection, in: glyphs)
  }

  /// The rects `selection`, a range of the built text, fills among `glyphs` (`selectionRects(in:)`'s rules); a search
  /// match is filled the same way.
  /// `shown`, the characters of `glyphs`, may be given when the caller has it.
  func highlightRects(of selection: NSRange, in glyphs: NSRange, shown known: NSRange? = nil) -> [CGRect] {
    let shown = known ?? layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    let characters = NSIntersectionRange(shown, selection)
    guard characters.length > 0 else { return [] }
    let selected = layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
    let text = storage.mutableString
    var rects: [CGRect] = []
    layoutManager.enumerateLineFragments(forGlyphRange: selected) { [self] _, used, _, line, _ in
      let lineCharacters = layoutManager.characterRange(forGlyphRange: line, actualGlyphRange: nil)
      var part = NSIntersectionRange(lineCharacters, selection)
      guard part.length > 0 else { return }
      // Not a raw line's number.
      let textStart = clampedToText(part.location)
      if textStart > part.location {
        part = NSRange(location: textStart, length: max(0, part.upperBound - textStart))
      }
      let reachesNewline = part.length > 0 && Self.isLineBreak(text.character(at: part.upperBound - 1))
      // Not the leading tabs of a list number.
      if part.location == lineCharacters.location {
        while part.length > 0, text.character(at: part.location) == 0x09 {
          part = NSRange(location: part.location + 1, length: part.length - 1)
        }
      }
      // Not the line's break, nor the white space before it when the selection runs through the line's end.
      if part.upperBound >= contentEnd(of: lineCharacters) {
        while part.length > 0, Self.isTrailingSpace(text.character(at: part.upperBound - 1)) {
          part.length -= 1
        }
      }
      // A code line: measured from glyph locations, shifted with its block and cut to the box.
      let codeBox = codeBoxIndex(containing: lineCharacters.location)
      if part.length > 0, let codeBox {
        let minX = codeX(atBoundary: part.location), maxX = codeX(atBoundary: part.upperBound)
        let line = CGRect(x: minX, y: used.minY, width: maxX - minX, height: used.height)
        if let shown = shownCodeRect(line, box: codeBox) { rects.append(shown) }
      } else if part.length > 0 {
        var rect = layoutManager.boundingRect(
          forGlyphRange: layoutManager.glyphRange(forCharacterRange: part, actualCharacterRange: nil), in: container)
        rect.origin.y = used.minY
        rect.size.height = used.height
        rects.append(rect)
      } else if reachesNewline, let codeBox {
        let mark = CGRect(x: codeX(atBoundary: part.location), y: used.minY, width: typography.px(4), height: used.height)
        if let shown = shownCodeRect(mark, box: codeBox) { rects.append(shown) }
      } else if reachesNewline {
        let markX = part.location < storage.length ? caretX(at: part.location) : used.minX
        rects.append(CGRect(x: markX, y: used.minY, width: typography.px(4), height: used.height))
      }
    }
    return rects
  }

  /// Fills the selection's rects among `glyphs`, drawn between the block decorations and the text, so the text stays
  /// on top.
  func drawSelection(in context: CGContext, glyphs: NSRange, origin: CGPoint) {
    let rects = selectionRects(in: glyphs)
    guard !rects.isEmpty else { return }
    context.saveGState()
    context.setFillColor(selectionColor)
    context.fill(rects.map { $0.offsetBy(dx: origin.x, dy: origin.y) })
    context.restoreGState()
  }

  /// The text of `range` as plain text, as shown: paragraphs on lines of their own, list bullets and numbers as text,
  /// no images or tables (each is one attachment character, left out), no line numbers on the raw page. Covers only
  /// the built text: for a range reaching `documentEnd`, build the rest first with `continueBuilding(budget:)`.
  public func plainText(for range: NSRange) -> String {
    plainTextJob(for: range).run()
  }

  /// What `plainText(for:)` needs from the page, taken now, so the text itself can be made off the main thread: for a
  /// whole long document that takes most of the time (about 170 ms for 50,000 lines).
  public func plainTextJob(for range: NSRange) -> PlainTextJob {
    let range = clamped(range)
    guard range.length > 0 else { return PlainTextJob(shown: "", rawLines: nil) }
    let text = storage.mutableString
    switch kind {
    case .raw:
      // Each line's text, without its number, as UTF-16 ranges in `shown`.
      var parts: [NSRange] = []
      var index = firstSpan(endingAfter: range.location)
      while index < spans.count, spans[index].characters.location < range.upperBound {
        let span = spans[index]
        let start = rawTextStart(of: span)
        let part = NSIntersectionRange(
          range, NSRange(location: start, length: max(0, span.characters.upperBound - start)))
        if part.length > 0 { parts.append(NSRange(location: part.location - range.location, length: part.length)) }
        index += 1
      }
      return PlainTextJob(shown: text.substring(with: range), rawLines: parts)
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
      let inserts = markers.keys.sorted().map { (offset: $0 - range.location, text: markers[$0]!) }
      return PlainTextJob(shown: text.substring(with: range), rawLines: nil, markers: inserts)
    }
  }

  /// Shown text tidied for the pasteboard: attachment characters and word joiners left out, line separators as
  /// newlines, a rule's no-break space as nothing, each line's leading tabs (list numbers are set with tabs) dropped,
  /// a number's tab as a space, trailing white space and trailing newlines dropped.
  nonisolated static func cleanedPlainText(_ shown: String) -> String {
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

  nonisolated static func trimmedTrailingNewlines(_ text: String) -> String {
    var text = text
    while text.last == "\n" { text.removeLast() }
    return text
  }

  // MARK: Helpers

  /// `range` within the built text.
  func clamped(_ range: NSRange) -> NSRange {
    NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
  }

  private static func isLineBreak(_ character: unichar) -> Bool { character == 0x0A || character == 0x2028 }

  private static func isTrailingSpace(_ character: unichar) -> Bool {
    character == 0x0A || character == 0x2028 || character == 0x20 || character == 0x09 || character == 0xA0
  }

  /// The boundary before the line break or line separator that ends `characters`, if one does.
  private func contentEnd(of characters: NSRange) -> Int {
    var end = characters.upperBound
    if end > characters.location, end <= storage.length, Self.isLineBreak(storage.mutableString.character(at: end - 1)) {
      end -= 1
    }
    return end
  }

  /// The line fragment holding boundary `index`, from the text container's origin; nil when it is not laid out. The end
  /// of the text counts as its last line.
  private func lineRect(at index: Int) -> CGRect? {
    let length = storage.length
    guard length > 0 else { return nil }
    let character = min(index, length - 1)
    guard character < laidCharacters else { return nil }
    return lineFragment(ofCharacter: character)
  }

  /// The x of the insertion point at boundary `index`, from the text container's left edge, as shown: on a code line,
  /// shifted with its block.
  private func caretX(at index: Int) -> CGFloat {
    let length = storage.length
    guard length > 0 else { return 0 }
    let character = min(index, length - 1)
    if let box = codeBoxIndex(containing: character) { return codeX(atBoundary: index) - codeOffsetPx(box) }
    let glyph = layoutManager.glyphIndexForCharacter(at: character)
    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
    let x = fragment.minX + layoutManager.location(forGlyphAt: glyph).x
    if index >= length {
      return layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX
    }
    return x
  }

  /// On the raw page, `boundary` moved out of a line's number into its text; unchanged on the preview.
  private func clampedToText(_ boundary: Int) -> Int {
    guard kind == .raw, !spans.isEmpty else { return boundary }
    let index = min(firstSpan(endingAfter: boundary), spans.count - 1)
    return max(boundary, rawTextStart(of: spans[index]))
  }

  /// On the raw page, a boundary in a line's number moved back to the end of the line before (or the first line's
  /// text); unchanged on the preview.
  private func clampedBackward(_ boundary: Int) -> Int {
    guard kind == .raw, !spans.isEmpty else { return boundary }
    let index = min(firstSpan(endingAfter: boundary), spans.count - 1)
    guard boundary < rawTextStart(of: spans[index]) else { return boundary }
    return index > 0 ? contentEnd(of: spans[index - 1].characters) : rawTextStart(of: spans[0])
  }

  /// Where a raw line's text starts: after the tab, its number and the tab before the text.
  func rawTextStart(of span: BlockSpan) -> Int {
    span.characters.location + 2 + String(span.lines.start).utf16.count
  }

  /// The first raw span whose characters end after `character`; `spans.count` when none does. Raw spans are one per
  /// line, in order and contiguous.
  func firstSpan(endingAfter character: Int) -> Int {
    var low = 0, high = spans.count
    while low < high {
      let middle = (low + high) / 2
      if spans[middle].characters.upperBound <= character { low = middle + 1 } else { high = middle }
    }
    return low
  }
}

/// The text of a selection as the page shows it, taken from the page on the main thread; `run()` makes the plain text
/// from it on any thread.
public struct PlainTextJob: Sendable {
  /// The selected text as it is in the page.
  let shown: String
  /// On the raw page, the parts of `shown` that are line text rather than line numbers.
  let rawLines: [NSRange]?
  /// On the preview, the text to put in for each drawn list marker, at UTF-16 offsets into `shown`, in order.
  var markers: [(offset: Int, text: String)] = []

  /// The characters in `shown`.
  public var count: Int { shown.utf16.count }

  public func run() -> String {
    let text = shown as NSString
    guard let rawLines else {
      let withMarkers = NSMutableString()
      var cursor = 0
      for marker in markers {
        withMarkers.append(text.substring(with: NSRange(location: cursor, length: marker.offset - cursor)))
        withMarkers.append(marker.text)
        cursor = marker.offset
      }
      withMarkers.append(text.substring(from: cursor))
      return Page.cleanedPlainText(withMarkers as String)
    }
    let lines = NSMutableString()
    for part in rawLines { lines.append(text.substring(with: part)) }
    return Page.trimmedTrailingNewlines(lines as String)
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
