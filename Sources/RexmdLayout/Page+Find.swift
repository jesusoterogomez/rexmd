import AppKit
import RexmdTerminal

/// What a page keeps of a search for text: the query, the matches found so far, the current one, and how far the search
/// has gone.
struct PageFind {
  var query = ""
  var caseSensitive = false
  /// The matches found so far, in text order and never overlapping.
  var matches: [NSRange] = []
  var current: Int?
  /// A copy of the built text, made a window ahead of the search as it goes. The text storage's own string is slow to
  /// search, and the copy is searched in steps.
  var text = NSMutableString()
  /// Where the next step looks from: at or after the end of the last match, and a query's length short of the end of the
  /// text searched, so a match across the end of the text built so far is found once the rest is built.
  var cursor = 0
  /// The length of the text searched through.
  var reached = 0
}

/// Finding text on the page.
///
/// The search runs over the page's text as built: for the preview the text as laid out (so `**bold**` is searched as
/// `bold`, and the text of tables and image alt text, which are attachments, is not searched), for the raw page each
/// source line's text without its line number. It runs in steps (`continueFind(budget:)`), over as much of the page as is
/// built, and again as more of it is. Matches never cross a line break. They are drawn behind the text, the current one
/// differently, and a match in a part of the page not laid out yet is drawn when that part is.
extension Page {
  /// Characters searched in one go; a step checks the clock between them.
  static let findWindow = 32_768
  /// Up to this many changed matches are redrawn each by itself; more are redrawn by bands (`changedRects`).
  private static let findRectLimit = 64

  /// The matches found so far.
  public var findMatchCount: Int { find.matches.count }
  /// The current match, an index into the matches; nil for none.
  public var findCurrentIndex: Int? { find.current }
  /// Whether the whole page is built and searched: the matches found are all there are.
  public var isFindComplete: Bool { !find.query.isEmpty && isFullyBuilt && find.reached >= storage.length }
  /// The characters of match `index`.
  public func findMatch(_ index: Int) -> NSRange { find.matches[index] }

  /// The first match found so far that starts at or after `character`; nil when there is none.
  public func firstFindMatch(atOrAfter character: Int) -> Int? {
    var low = 0, high = find.matches.count
    while low < high {
      let middle = (low + high) / 2
      if find.matches[middle].location < character { low = middle + 1 } else { high = middle }
    }
    return low < find.matches.count ? low : nil
  }

  /// The last match found so far that starts before `character`; nil when there is none.
  public func lastFindMatch(before character: Int) -> Int? {
    let after = firstFindMatch(atOrAfter: character) ?? find.matches.count
    return after > 0 ? after - 1 : nil
  }

  /// Starts a search for `query`, forgetting the matches of the last one; an empty query ends the search. Returns the
  /// page rects to redraw: where the old matches were drawn. The matches of the new search come from `continueFind`.
  @discardableResult public func startFind(query: String, caseSensitive: Bool) -> [CGRect] {
    let old = changedRects(for: find.matches[...])
    find.query = query
    find.caseSensitive = caseSensitive
    find.matches = []
    find.current = nil
    find.cursor = 0
    find.reached = 0
    return old
  }

  /// Ends the search. Returns the page rects to redraw.
  public func clearFind() -> [CGRect] {
    startFind(query: "", caseSensitive: false)
  }

  /// Searches the built text for about `budget` further. Returns the page rects to redraw, where the new matches (laid
  /// out parts of the page only) are drawn.
  public func continueFind(budget: Duration) -> [CGRect] {
    guard !find.query.isEmpty else { return [] }
    let end = storage.length
    guard find.reached < end else { return [] }
    let queryLength = (find.query as NSString).length
    let options: NSString.CompareOptions = find.caseSensitive ? [.literal] : [.literal, .caseInsensitive]
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: budget)
    var found: [NSRange] = []
    var cursor = find.cursor, floor = find.cursor
    repeat {
      // The built text is copied a window ahead of the search, so a step copies little more than it searches.
      if cursor + Self.findWindow > find.text.length { copyFindText(through: min(end, cursor + 2 * Self.findWindow)) }
      let windowEnd = min(end, cursor + Self.findWindow)
      let hit = find.text.range(
        of: find.query, options: options, range: NSRange(location: cursor, length: windowEnd - cursor))
      if hit.location != NSNotFound {
        if isFindMatch(hit) {
          found.append(hit)
          floor = hit.upperBound
        } else {
          floor = hit.location + 1
        }
        cursor = floor
      } else if windowEnd >= end {
        cursor = end
      } else {
        // The next window starts a query's length short of this one's end: a match across the edge is not missed.
        cursor = max(cursor + 1, windowEnd - queryLength + 1)
      }
    } while cursor < end && clock.now < deadline
    if cursor >= end {
      find.reached = end
      find.cursor = max(floor, end - (queryLength - 1))
    } else {
      find.cursor = cursor
    }
    let first = find.matches.count
    find.matches += found
    return changedRects(for: find.matches[first...])
  }

  /// Makes match `index` the current one (nil for none). Returns the page rects to redraw.
  public func setCurrentFindMatch(_ index: Int?) -> [CGRect] {
    let new = index.flatMap { find.matches.indices.contains($0) ? $0 : nil }
    let old = find.current
    guard old != new else { return [] }
    find.current = new
    return Self.mergedBands([old, new].compactMap { $0 }.compactMap { laidOutRect(of: find.matches[$0]) })
  }

  /// Scrolls the code block that holds match `index` sideways, when it holds it and the match is not wholly in view, so
  /// the match shows: its start a little in from the left edge (or as much of it as fits). Returns the block's number
  /// and the page rects to redraw; nil when the match is not in a code block, is not laid out, or already shows.
  public func revealFindMatchSideways(_ index: Int) -> (block: Int, rects: [CGRect])? {
    guard find.matches.indices.contains(index) else { return nil }
    let range = find.matches[index]
    guard range.upperBound <= laidCharacters, let block = codeBoxIndex(containing: range.location) else { return nil }
    let clip = codeClip(of: codeBoxes[block])
    let minX = codeX(atBoundary: range.location), maxX = codeX(atBoundary: range.upperBound)
    let offset = codeOffsetPx(block)
    guard minX - offset < clip.minX || maxX - offset > clip.maxX else { return nil }
    let rects = scrollCodeBlock(block, byPx: Double(minX - clip.minX - typography.px(24) - offset))
    return rects.isEmpty ? nil : (block, rects)
  }

  // MARK: Drawing

  /// Fills the matches among `glyphs`, between the block decorations and the selection: every match in the theme's
  /// yellow, the current one in its accent.
  func drawFindMatches(in context: CGContext, glyphs: NSRange, origin: CGPoint) {
    guard !find.matches.isEmpty else { return }
    let shown = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    // The first match that ends after the first character shown.
    var low = 0, high = find.matches.count
    while low < high {
      let middle = (low + high) / 2
      if find.matches[middle].upperBound <= shown.location { low = middle + 1 } else { high = middle }
    }
    var others: [CGRect] = [], current: [CGRect] = []
    var index = low
    while index < find.matches.count, find.matches[index].location < shown.upperBound {
      let rects = highlightRects(of: clamped(find.matches[index]), in: glyphs, shown: shown)
      if index == find.current { current += rects } else { others += rects }
      index += 1
    }
    context.saveGState()
    defer { context.restoreGState() }
    if !others.isEmpty {
      context.setFillColor(Self.color(theme.palette[3], alpha: Self.findAlpha))
      context.fill(others.map { $0.offsetBy(dx: origin.x, dy: origin.y) })
    }
    if !current.isEmpty {
      context.setFillColor(Self.color(theme.accent, alpha: Self.currentFindAlpha))
      context.fill(current.map { $0.offsetBy(dx: origin.x, dy: origin.y) })
    }
  }

  /// How much of the theme's yellow, and of its accent for the current match, covers the page behind a match.
  static let findAlpha: CGFloat = 0.34
  static let currentFindAlpha: CGFloat = 0.55

  private static func color(_ color: RGB, alpha: CGFloat) -> CGColor {
    CGColor(
      srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: alpha)
  }

  // MARK: Helpers

  /// Adds the built text up to character `end` to the searched copy, when it does not reach that far.
  private func copyFindText(through end: Int) {
    let have = find.text.length
    guard end > have else { return }
    find.text.append(storage.mutableString.substring(with: NSRange(location: have, length: end - have)))
  }

  /// Whether `hit` is a match: on the raw page, a line's text and not its number.
  private func isFindMatch(_ hit: NSRange) -> Bool {
    guard kind == .raw else { return true }
    let index = firstSpan(endingAfter: hit.location)
    guard index < spans.count else { return false }
    let span = spans[index]
    return hit.location >= rawTextStart(of: span) && hit.upperBound <= span.characters.upperBound
  }

  /// The page rects to redraw for `ranges` (in text order) changing: the laid-out lines of each, joined where they
  /// touch. Many matches at once are measured a band at a time instead: one rect per `findBandHeight` of page that
  /// holds any, from its first match to its last, so stretches of page without matches keep their tiles. Past
  /// `findBandLimit` bands the rest is one rect to the last match, which bounds the work.
  private func changedRects(for ranges: ArraySlice<NSRange>) -> [CGRect] {
    let laid = ranges.prefix { $0.location < laidCharacters }
    guard !laid.isEmpty else { return [] }
    if laid.count <= Self.findRectLimit { return Self.mergedBands(laid.compactMap { laidOutRect(of: $0) }) }
    var rects: [CGRect] = []
    var index = laid.startIndex
    while index < laid.endIndex, let first = laidOutRect(of: laid[index]) {
      guard rects.count < Self.findBandLimit else {
        if let last = laid.last.flatMap(laidOutRect(of:)) { rects.append(first.union(last)) }
        break
      }
      let bandEnd = character(startingLineAtY: (floor(first.minY / Self.findBandHeight) + 1) * Self.findBandHeight)
      // The first match past the band, by binary search: the matches are in text order.
      var low = index + 1, high = laid.endIndex
      while low < high {
        let middle = (low + high) / 2
        if laid[middle].location < bandEnd { low = middle + 1 } else { high = middle }
      }
      let last = laidOutRect(of: laid[low - 1]) ?? first
      rects.append(first.union(last))
      index = low
    }
    return Self.mergedBands(rects)
  }

  /// The height of page a band of many changed matches covers at most: a tile's.
  static let findBandHeight: CGFloat = 512
  /// The most bands measured for one change of many matches.
  static let findBandLimit = 128

  /// The first character of the laid-out line at page y `y` or the first line below it; `laidCharacters` past the
  /// laid-out text.
  private func character(startingLineAtY y: CGFloat) -> Int {
    let containerY = y - textTop
    guard containerY < laidHeight else { return laidCharacters }
    guard containerY > 0 else { return 0 }
    let glyph = layoutManager.glyphIndex(for: CGPoint(x: 0, y: containerY), in: container)
    var line = NSRange()
    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line, withoutAdditionalLayout: true)
    let characters = layoutManager.characterRange(forGlyphRange: line, actualGlyphRange: nil)
    // A line that starts above `y` belongs to the band above.
    return min(laidCharacters, fragment.minY < containerY ? characters.upperBound : characters.location)
  }

  /// `rects` with those that overlap or touch vertically joined, top to bottom.
  static func mergedBands(_ rects: [CGRect]) -> [CGRect] {
    var bands: [CGRect] = []
    for rect in rects.sorted(by: { $0.minY < $1.minY }) {
      if let last = bands.last, rect.minY <= last.maxY {
        bands[bands.count - 1] = last.union(rect)
      } else {
        bands.append(rect)
      }
    }
    return bands
  }
}
