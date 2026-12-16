import AppKit
import RexmdDocument
import os

public enum PageKind: Sendable {
  case preview, raw
}

/// Supplies the images a page shows.
public protocol ImageProviding: Sendable {
  func image(source: String) -> CGImage?
}

/// A highlighted stretch of a code block. `range` counts UTF-16 code units from the start of the code.
public struct HighlightToken: Equatable, Sendable {
  public var range: Range<Int>
  /// A highlight.js scope, such as `keyword` or `title.function`.
  public var scope: String

  public init(range: Range<Int>, scope: String) {
    self.range = range
    self.scope = scope
  }
}

/// Syntax-highlighting results for code blocks, by language and code text.
///
/// `request(language:code:onReady:)` highlights on a serial background queue with highlight.js, whose
/// `JSContext` is made on the first request; results are kept for the store's life. The cache and the callbacks
/// waiting for it are guarded by a lock, so the store can be used from any thread.
public final class HighlightStore: Sendable {
  /// Code longer than this, in UTF-16 code units, is not highlighted: its tokens are empty.
  static let maximumCodeLength = 200_000

  private struct Key: Hashable {
    var language: String
    var code: String
  }

  private struct State {
    var tokens: [Key: [HighlightToken]] = [:]
    /// Callbacks for the pairs being highlighted.
    var waiting: [Key: [@MainActor () -> Void]] = [:]
    var highlightCount = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let queue = DispatchQueue(label: "rexmd.highlight", qos: .utility)
  /// Used only on `queue`.
  private let highlighter = Highlighter()

  public init() {}

  /// The tokens for `code` in `language`, or `nil` when none are known yet. Empty for a language highlight.js
  /// does not know and for code over the size limit.
  public func tokens(language: String, code: String) -> [HighlightToken]? {
    let key = Key(language: language, code: code)
    return state.withLock { $0.tokens[key] }
  }

  /// Highlights run so far. A pair is highlighted at most once.
  var highlightCount: Int { state.withLock { $0.highlightCount } }

  /// Starts highlighting on a background queue; calls `onReady` on the main queue when new tokens exist.
  ///
  /// A pair already known or being highlighted is not highlighted again; `onReady` is still called exactly once,
  /// on the main queue, once its tokens are known.
  public func request(language: String, code: String, onReady: @escaping @MainActor () -> Void) {
    enum Next { case notify, wait, highlight }
    let key = Key(language: language, code: code)
    let isTooLong = code.utf16.count > Self.maximumCodeLength
    let next = state.withLock { state -> Next in
      if state.tokens[key] != nil { return .notify }
      if state.waiting[key] != nil {
        state.waiting[key]?.append(onReady)
        return .wait
      }
      if isTooLong {
        state.tokens[key] = []
        return .notify
      }
      state.waiting[key] = [onReady]
      state.highlightCount += 1
      return .highlight
    }
    switch next {
    case .notify:
      DispatchQueue.main.async { onReady() }
    case .wait:
      break
    case .highlight:
      queue.async { [self] in
        let tokens = highlighter.tokens(language: language, code: code)
        let callbacks = state.withLock { state in
          state.tokens[key] = tokens
          return state.waiting.removeValue(forKey: key) ?? []
        }
        DispatchQueue.main.async {
          for callback in callbacks { callback() }
        }
      }
    }
  }
}

/// A document laid out for drawing, in device pixels with y increasing downward.
///
/// The text is built and laid out from the top. The source's first 2,000 lines are built when the page is
/// made; the rest is built as layout reaches it, or in `continueLayout(budget:)`.
///
/// Positions above `laidOutHeightPx` are exact and never change. Positions at or below it are estimates from
/// the average height per character of text so far, with built images and tables counted at their known heights:
/// they move, up or down, whenever more of the page is laid out by
/// `ensureLayout`, `continueLayout` or `draw`. `ensureLayout(throughSourceLine:)` makes one line's position
/// exact; once `isLayoutComplete`, every value is exact.
@MainActor
public final class Page {
  public let kind: PageKind
  private let theme: Theme
  private let typography: Typography
  private let storage = NSTextStorage()
  private let layoutManager = PageLayoutManager()
  private let container: NSTextContainer
  /// Builds the text: top-level blocks for the preview, source lines for the raw page.
  private var builder: any PageTextBuilder
  private let lineCount: Int
  /// The last source line of any built unit.
  private var builtThroughLine = 0
  /// Every block's characters and source lines, in page order.
  private var spans: [BlockSpan] = []
  /// False when a block comes before one with lower line numbers, as footnote definitions can.
  private var spansAreInLineOrder = true
  /// Every link's characters and destination, in page order. Links are not followed yet.
  private(set) var links: [PageLink] = []
  /// Every attachment's character, in page order, and the summed heights of the attachments up to and including
  /// each. An image or table is one character however tall, so estimates count attachments by these heights and
  /// leave them out of the height per character.
  private var attachmentCharacters: [Int] = []
  private var attachmentHeightsThrough: [CGFloat] = []
  /// Characters before this one are laid out.
  private var laidCharacters = 0
  /// The bottom of the laid-out text, from the top of the text container.
  private var laidHeight: CGFloat = 0
  /// The page position of the text container's top: the top margin, plus room for a decoration that
  /// reaches above the first line, such as the front-matter table's border.
  private var textTop: CGFloat = 0
  /// Characters in one `continueLayout` layout step, adjusted after every step so a step takes about
  /// `stepShare` of the budget. A step's cost is a fixed part, which grows further down the page, plus a part
  /// per character, so the size is found by measuring rather than computed from one rate.
  private var layoutStepCharacters = 1_000
  /// Measured speed of building, in source lines per second.
  private var buildLinesPerSecond = 100_000.0
  /// Highlighting results; `nil` for the raw page.
  private let highlights: HighlightStore?
  /// Built code blocks whose tokens were not known when they were built, in page order.
  private var pendingHighlights: [PageCodeBlock] = []

  /// Called on the main queue when tokens for one of the page's code blocks have arrived; call
  /// `applyPendingHighlights()` then and redraw the rects it returns.
  public var onHighlightsReady: (@MainActor () -> Void)?
  /// Every built image's cell, in page order.
  private var imageCells: [ImageAttachmentCell] = []
  /// Characters of images whose decode finished since the last `takeReadyImageRects()`.
  private var finishedImages: [Int] = []

  /// Called on the main queue each time one or more images finished decoding, after being drawn for the first time
  /// with a placeholder; call `takeReadyImageRects()` then and redraw the rects it returns.
  public var onImagesReady: (@MainActor () -> Void)?

  /// Source lines built when the page is made.
  private static let initialLines = 2_000
  /// Source lines built at a time once layout reaches the end of the built text.
  private static let batchLines = 100
  /// Characters laid out at a time by `ensureLayout(throughY:)`.
  private static let layoutChunk = 1_000
  /// Bounds on `layoutStepCharacters`, and the fewest source lines a `continueLayout` build step asks for.
  private static let layoutStepRange = 100...50_000
  private static let minimumBuildStep = 5
  /// The share of a `continueLayout` budget one step aims to take, leaving room for variation.
  private static let stepShare = 0.45
  /// Slack, in pixels or lines, for floating-point rounding when mapping positions back to lines.
  private static let tolerance: CGFloat = 0.001

  /// The document rendered: headings, lists, code boxes, tables and images.
  public convenience init(
    preview document: Document, theme: Theme, metrics: LayoutMetrics, images: any ImageProviding,
    highlights: HighlightStore
  ) {
    let typography = Typography(metrics: metrics)
    self.init(
      kind: .preview, theme: theme, typography: typography, lineCount: document.lineCount,
      builder: AttributedBuilder(
        blocks: document.blocks, theme: theme, typography: typography, images: images, highlights: highlights),
      highlights: highlights)
  }

  /// The document's source as written: one monospaced paragraph per source line, numbered in a gutter on the left
  /// and coloured by the block holding it. Every source line is its own unit, so line positions are exact once laid out.
  public convenience init(raw document: Document, theme: Theme, metrics: LayoutMetrics) {
    let typography = Typography(metrics: metrics)
    self.init(
      kind: .raw, theme: theme, typography: typography, lineCount: document.lineCount,
      builder: RawBuilder(document: document, theme: theme, typography: typography))
  }

  private init(
    kind: PageKind, theme: Theme, typography: Typography, lineCount: Int, builder: any PageTextBuilder,
    highlights: HighlightStore? = nil
  ) {
    self.kind = kind
    self.theme = theme
    self.typography = typography
    self.lineCount = lineCount
    self.builder = builder
    self.highlights = highlights
    container = NSTextContainer(size: CGSize(width: typography.contentWidth, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layoutManager.allowsNonContiguousLayout = true
    // Layout happens only when asked for, so its cost lands where the caller expects it.
    layoutManager.backgroundLayoutEnabled = false
    layoutManager.codeCornerRadius = typography.codeCornerRadius
    layoutManager.frontMatterCornerRadius = typography.frontMatterCornerRadius
    layoutManager.barWidth = typography.barWidth
    layoutManager.ruleThickness = typography.ruleThickness
    layoutManager.hairline = typography.hairline
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
    build(startingAtOrBefore: Self.initialLines, until: nil)
    textTop = typography.margin + builder.leadingPad
    // A first measured stretch gives the height estimate its average.
    layOutNextChunk()
  }

  /// The page's height: margins and the laid-out text, plus an estimate for the rest. Exact once
  /// `isLayoutComplete`; until then an estimate that changes as layout proceeds.
  public var heightPx: Int {
    let content = estimatedY(forCharacter: storage.length + estimatedUnbuiltCharacters)
    return max(1, Int((textTop + content + typography.margin).rounded(.up)))
  }

  /// Every page position above this one is exact and will not change. Equals `heightPx` once
  /// `isLayoutComplete`.
  public var laidOutHeightPx: CGFloat {
    isLayoutComplete ? CGFloat(heightPx) : textTop + laidHeight
  }

  public var isLayoutComplete: Bool {
    isFullyBuilt && laidCharacters >= storage.length
  }

  private var isFullyBuilt: Bool { builder.nextUnitFirstLine == nil }

  /// Lays out the page from the top until the text reaches page position `y`, or to the end for `.infinity`.
  /// Runs synchronously with no time bound; a target far below the laid-out part costs layout of everything
  /// above it (about 0.7 s for a 50,000-line document).
  public func ensureLayout(throughY y: Double) {
    guard y.isFinite else {
      build(startingAtOrBefore: nil, until: nil)
      layOut(throughCharacter: storage.length)
      return
    }
    let target = CGFloat(y) - textTop
    while laidHeight < target {
      if laidCharacters < storage.length {
        // One call through the estimated character at the target: each layout call has a fixed cost.
        let before = laidCharacters
        // Clamped before converting, so a huge finite target cannot overflow `Int`.
        let estimated =
          heightPerCharacter > 0 ? Int(min((target - laidHeight) / heightPerCharacter, CGFloat(storage.length))) : 0
        layOut(throughCharacter: min(storage.length, before + max(estimated, 0) + Self.layoutChunk))
        if laidCharacters == before { break }
      } else if !isFullyBuilt {
        // Build one batch reaching the estimated line at the target, rather than many small ones.
        let reach = max(Self.batchLines, estimatedLinesBetweenBuiltEnd(and: target) + Self.batchLines)
        build(startingAtOrBefore: builtThroughLine + reach, until: nil)
      } else {
        break
      }
    }
  }

  /// Lays out the page from the top through the block holding source line `line` (or the next block, for a
  /// line between blocks). Afterwards `y(forSourceLine: line)` is exact and above `laidOutHeightPx`.
  /// Runs synchronously with no time bound, like `ensureLayout(throughY:)`.
  public func ensureLayout(throughSourceLine line: Int) {
    while spanIndex(forLine: line) == nil && !isFullyBuilt {
      build(startingAtOrBefore: max(line, builtThroughLine + Self.batchLines), until: nil)
    }
    if let index = spanIndex(forLine: line) {
      layOut(throughCharacter: spans[index].characters.upperBound)
    } else {
      layOut(throughCharacter: storage.length)
    }
  }

  /// Builds and lays out more of the page within `budget`. Each step is sized from earlier steps to take about
  /// 45 % of the budget, and another step starts only while twice the last step's time is left, so a call stays
  /// within the budget unless a step costs more than twice the one before it. The first step always runs, and a
  /// single top-level block is never split, so one very large block can still overrun. Returns true when the
  /// page is complete.
  @discardableResult public func continueLayout(budget: Duration) -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: budget)
    let target = Self.seconds(budget) * Self.stepShare
    var lastStep: Duration?
    while !isLayoutComplete {
      let started = clock.now
      // A step can cost up to about twice the one before it, as when it lays out freshly built text.
      if let lastStep, started + lastStep * 2 > deadline { break }
      if laidCharacters < storage.length {
        let before = laidCharacters
        layOut(throughCharacter: min(storage.length, before + layoutStepCharacters))
        guard laidCharacters > before else { break }
        // Move toward the size that takes `target`, by at most a factor of √2 at a time. A step cut short by
        // the end of the built text says little about a full step, so it leaves the size alone.
        if laidCharacters - before >= layoutStepCharacters * 3 / 4 {
          let ratio = min(2, max(0.5, target / max(Self.seconds(clock.now - started), 1e-6)))
          let next = Int(Double(layoutStepCharacters) * ratio.squareRoot())
          layoutStepCharacters = min(max(next, Self.layoutStepRange.lowerBound), Self.layoutStepRange.upperBound)
        }
      } else {
        let lines = max(Self.minimumBuildStep, Int(target * buildLinesPerSecond))
        let before = builtThroughLine
        build(startingAtOrBefore: before + lines, until: started.advanced(by: .seconds(target)))
        let elapsed = Self.seconds(clock.now - started)
        if builtThroughLine > before, elapsed > 0 {
          // Lean toward the slower measurement, so the next build step is more likely to fit.
          let measured = Double(builtThroughLine - before) / elapsed
          buildLinesPerSecond = measured < buildLinesPerSecond ? measured : 0.7 * buildLinesPerSecond + 0.3 * measured
        }
      }
      lastStep = clock.now - started
    }
    return isLayoutComplete
  }

  private static func seconds(_ duration: Duration) -> Double {
    let (seconds, attoseconds) = duration.components
    return Double(seconds) + Double(attoseconds) * 1e-18
  }

  /// The page position of the top of source line `line`. A line between blocks maps to the next block's top.
  ///
  /// Exact when the result is above `laidOutHeightPx` (call `ensureLayout(throughSourceLine:)` to make it so);
  /// otherwise an estimate that changes as layout proceeds. Never decreases as `line` grows.
  public func y(forSourceLine line: Int) -> Double {
    var y: CGFloat
    if let index = spanIndex(forLine: line) {
      let span = spans[index]
      let (top, bottom) = verticalExtent(of: span)
      let lineCount = span.lines.end - span.lines.start + 1
      let fraction = CGFloat(max(0, line - span.lines.start)) / CGFloat(lineCount)
      y = top + fraction * (bottom - top)
      // Inside a block whose end is not laid out, the bottom is an estimate, so keep the result out of the exact part.
      if line > span.lines.start && span.characters.upperBound - 1 >= laidCharacters {
        y = max(y, laidHeight)
      }
    } else {
      let unbuiltLines = isFullyBuilt ? 0 : max(0, line - builtThroughLine)
      y = estimatedY(forCharacter: CGFloat(storage.length) + CGFloat(unbuiltLines) * charactersPerLine)
    }
    return Double(textTop + y)
  }

  /// The source line shown at page position `y`; a block's top shows that block.
  ///
  /// Exact for `y` above `laidOutHeightPx`; otherwise an estimate that changes as layout proceeds.
  public func sourceLine(atY y: Double) -> Int {
    guard !spans.isEmpty else { return 1 }
    // A hair below `y`, so a position from `y(forSourceLine:)` maps back despite rounding.
    let target = CGFloat(y) - textTop + Self.tolerance
    // The last span whose top is at or above the target.
    var low = 0, high = spans.count
    while low < high {
      let middle = (low + high) / 2
      if verticalExtent(of: spans[middle]).top <= target { low = middle + 1 } else { high = middle }
    }
    guard low > 0 else { return spans[0].lines.start }
    let index = low - 1
    let span = spans[index]
    let (top, bottom) = verticalExtent(of: span)
    if target < bottom {
      let lineCount = span.lines.end - span.lines.start + 1
      let offset = Int((target - top) / (bottom - top) * CGFloat(lineCount))
      return span.lines.start + min(max(offset, 0), lineCount - 1)
    }
    if index == spans.count - 1, !isFullyBuilt, heightPerCharacter > 0, charactersPerLine > 0 {
      let unlaid = unlaidAttachments(before: CGFloat(storage.length))
      let character =
        CGFloat(laidCharacters) + (target - laidHeight - unlaid.height) / heightPerCharacter + CGFloat(unlaid.count)
      // Clamped before converting, so a huge finite `y` cannot overflow `Int`.
      let lines = min((character - CGFloat(storage.length)) / charactersPerLine, CGFloat(lineCount))
      let line = builtThroughLine + Int((lines + Self.tolerance).rounded(.down))
      return min(max(line, span.lines.end), max(lineCount, span.lines.end))
    }
    return span.lines.end
  }

  /// Draws the part of the page in `rect`, given in page pixels, so that `rect`'s top-left corner lands on the
  /// context's origin. Fills `rect` with the background, then draws block decorations, then text.
  ///
  /// The context must already be flipped: its user space has the origin at its top-left corner and y increasing
  /// downward. `draw` only translates by `-rect.origin`.
  ///
  /// Lays out synchronously, with no time bound, through `rect.maxY`. A `rect` far below `laidOutHeightPx` costs
  /// layout of everything above it, about 0.7 s for a 50,000-line document; lay out ahead with
  /// `continueLayout(budget:)` to avoid that.
  public func draw(rect: CGRect, in context: CGContext) {
    ensureLayout(throughY: Double(rect.maxY))
    context.saveGState()
    defer { context.restoreGState() }
    context.translateBy(x: -rect.minX, y: -rect.minY)
    context.clip(to: rect)
    context.setFillColor(theme.background.cgColor)
    context.fill(rect)

    let origin = CGPoint(x: typography.contentX, y: textTop)
    let glyphs = layoutManager.glyphRange(
      forBoundingRectWithoutAdditionalLayout: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
    guard glyphs.length > 0 else { return }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
    layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
  }

  // MARK: Highlighting

  /// Re-applies colours for code blocks whose tokens have arrived. Returns the page-coordinate rects that changed.
  ///
  /// Only colours change, never layout, so every position stays as it was. A rect covers the laid-out lines of a
  /// code block that received colours, across the content column; parts not laid out yet are not drawn yet either.
  public func applyPendingHighlights() -> [CGRect] {
    guard let highlights, !pendingHighlights.isEmpty else { return [] }
    var rects: [CGRect] = []
    var applied = 0
    defer { pendingHighlights.removeFirst(applied) }
    // Each lookup hashes the whole code, so the scan stops at the first block still waiting. The store highlights in
    // the order of requests and the page requests in page order, so the blocks after it wait at most until its
    // tokens arrive and bring another call.
    for code in pendingHighlights {
      guard let tokens = highlights.tokens(language: code.language, code: code.text) else { break }
      applied += 1
      guard !tokens.isEmpty else { continue }
      // Temporary attributes change drawing only. Changing the text storage's colours would invalidate the
      // layout of the code's lines, which would then be laid out again.
      AttributedBuilder.forEachHighlight(
        tokens, codeStart: code.characters.location, codeLength: code.characters.length, theme: theme
      ) { range, color in
        layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
      }
      if let rect = laidOutRect(of: code.characters) { rects.append(rect) }
    }
    return rects
  }

  /// The first character TextKit has not laid out, for tests that check layout is not invalidated.
  var firstUnlaidCharacterIndex: Int { layoutManager.firstUnlaidCharacterIndex() }

  // MARK: Images

  /// The page-coordinate rects of laid-out images whose decode finished since the last call: each now draws its
  /// bitmap, or its alt text when the decode failed, instead of the placeholder. Never changes layout: an image's size
  /// is fixed when its text is built.
  public func takeReadyImageRects() -> [CGRect] {
    defer { finishedImages.removeAll() }
    return finishedImages.compactMap { character in
      character < laidCharacters ? imageRect(at: character) : nil
    }
  }

  /// The page rect an image at `character` is drawn in: its cell sits on the baseline of its line, and its origin is
  /// rounded to whole pixels as the cell rounds it when drawing.
  private func imageRect(at character: Int) -> CGRect? {
    guard let cell = layoutManager.textStorage?.attribute(.attachment, at: character, effectiveRange: nil)
      .flatMap({ ($0 as? NSTextAttachment)?.attachmentCell as? ImageAttachmentCell })
    else { return nil }
    let glyph = layoutManager.glyphIndexForCharacter(at: character)
    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
    let baseline = layoutManager.location(forGlyphAt: glyph)
    let size = cell.cellSize()
    let origin = CGPoint(
      x: (typography.contentX + fragment.minX + baseline.x).rounded(),
      y: (textTop + fragment.minY + baseline.y - size.height).rounded())
    return CGRect(origin: origin, size: size)
  }

  /// Whether an image has started decoding and not finished, for tests that wait for images.
  var isDecodingImages: Bool { imageCells.contains { $0.isDecoding } }

  /// The page's image cells, in page order, for tests.
  var images: [ImageAttachmentCell] { imageCells }

  /// The page rect of the laid-out lines of `characters`, across the content column, or `nil` when none is laid out.
  private func laidOutRect(of characters: NSRange) -> CGRect? {
    let last = min(characters.upperBound, laidCharacters) - 1
    guard characters.length > 0, last >= characters.location else { return nil }
    let top = lineFragment(ofCharacter: characters.location).minY, bottom = lineFragment(ofCharacter: last).maxY
    return CGRect(x: typography.contentX, y: textTop + top, width: typography.contentWidth, height: bottom - top)
  }

  // MARK: Building

  /// Builds units not built yet, at least one, while they start at or before `line` (all when `nil`) and the
  /// clock is before `deadline`, then appends them to the text.
  private func build(startingAtOrBefore line: Int?, until deadline: ContinuousClock.Instant?) {
    guard !isFullyBuilt else { return }
    let clock = ContinuousClock()
    repeat {
      builtThroughLine = max(builtThroughLine, builder.appendNextUnit())
    } while builder.nextUnitFirstLine.map({ next in line.map { next <= $0 } ?? true }) ?? false
      && deadline.map({ clock.now < $0 }) ?? true
    let batch = builder.finishBatch()
    if spansAreInLineOrder, let previous = spans.last, let next = batch.spans.first {
      spansAreInLineOrder = next.lines.start >= previous.lines.end
    }
    if spansAreInLineOrder {
      spansAreInLineOrder = zip(batch.spans, batch.spans.dropFirst()).allSatisfy { $1.lines.start >= $0.lines.end }
    }
    spans += batch.spans
    links += batch.links
    for attachment in batch.attachments {
      attachmentCharacters.append(attachment.character)
      attachmentHeightsThrough.append((attachmentHeightsThrough.last ?? 0) + attachment.height)
      if let cell = attachment.image {
        imageCells.append(cell)
        let character = attachment.character
        cell.onFinished = { [weak self] in
          guard let self else { return }
          finishedImages.append(character)
          onImagesReady?()
        }
      }
    }
    storage.append(batch.text)
    if let highlights {
      for code in batch.unhighlightedCode {
        pendingHighlights.append(code)
        highlights.request(language: code.language, code: code.text) { [weak self] in self?.onHighlightsReady?() }
      }
    }
  }

  // MARK: Layout state

  private func layOutNextChunk() {
    guard laidCharacters < storage.length else { return }
    let length = min(Self.layoutChunk, storage.length - laidCharacters)
    layoutManager.ensureLayout(forCharacterRange: NSRange(location: laidCharacters, length: length))
    refreshLaidState()
  }

  /// Lays out every character before `end` in one call.
  private func layOut(throughCharacter end: Int) {
    guard laidCharacters < end else { return }
    layoutManager.ensureLayout(forCharacterRange: NSRange(location: laidCharacters, length: end - laidCharacters))
    refreshLaidState()
  }

  /// Source lines expected between the end of the built text and container position `y`, from the averages so far.
  private func estimatedLinesBetweenBuiltEnd(and y: CGFloat) -> Int {
    let pixelsPerLine = heightPerCharacter * charactersPerLine
    guard pixelsPerLine > 0 else { return 0 }
    let builtEnd = estimatedY(forCharacter: storage.length)
    // Clamped before converting, so a huge finite `y` cannot overflow `Int`.
    return Int(min((max(0, y - builtEnd) / pixelsPerLine).rounded(.up), CGFloat(lineCount)))
  }

  private func refreshLaidState() {
    laidCharacters = layoutManager.firstUnlaidCharacterIndex()
    laidHeight = laidCharacters > 0 ? lineFragment(ofCharacter: laidCharacters - 1).maxY : 0
  }

  private func lineFragment(ofCharacter character: Int) -> CGRect {
    let glyph = layoutManager.glyphIndexForCharacter(at: character)
    return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
  }

  /// The average height of a laid-out character, leaving out attachments and their heights.
  private var heightPerCharacter: CGFloat {
    let laid = attachments(before: laidCharacters)
    let characters = laidCharacters - laid.count
    return characters > 0 ? max(0, laidHeight - laid.height) / CGFloat(characters) : 0
  }

  /// The number and summed height of attachments at characters before `character`.
  private func attachments(before character: Int) -> (count: Int, height: CGFloat) {
    var low = 0, high = attachmentCharacters.count
    while low < high {
      let middle = (low + high) / 2
      if attachmentCharacters[middle] < character { low = middle + 1 } else { high = middle }
    }
    return (low, low > 0 ? attachmentHeightsThrough[low - 1] : 0)
  }

  /// The number and summed height of attachments from the first unlaid character up to `character`.
  private func unlaidAttachments(before character: CGFloat) -> (count: Int, height: CGFloat) {
    guard !attachmentCharacters.isEmpty, character > CGFloat(laidCharacters) else { return (0, 0) }
    // Every attachment is before the end of the text, so positions past it count the same; clamping there also keeps
    // a huge position from overflowing `Int`.
    let end = attachments(before: Int(min(character, CGFloat(storage.length)).rounded(.up)))
    let laid = attachments(before: laidCharacters)
    return (end.count - laid.count, end.height - laid.height)
  }

  private var charactersPerLine: CGFloat {
    builtThroughLine > 0 ? CGFloat(storage.length) / CGFloat(builtThroughLine) : 0
  }

  /// Characters expected from the units not built yet, from the source lines they cover.
  private var estimatedUnbuiltCharacters: Int {
    isFullyBuilt ? 0 : Int(CGFloat(max(0, lineCount - builtThroughLine)) * charactersPerLine)
  }

  /// The y of character `character` from the top of the text container, past the laid-out text: the laid-out
  /// height, plus the attachments beyond it at their heights, plus its other characters at the average height per
  /// character so far.
  private func estimatedY(forCharacter character: Int) -> CGFloat {
    estimatedY(forCharacter: CGFloat(character))
  }

  private func estimatedY(forCharacter character: CGFloat) -> CGFloat {
    let unlaid = unlaidAttachments(before: character)
    return laidHeight + max(0, character - CGFloat(laidCharacters) - CGFloat(unlaid.count)) * heightPerCharacter
      + unlaid.height
  }

  /// The top and bottom of `span`'s line fragments, from the top of the text container.
  private func verticalExtent(of span: BlockSpan) -> (top: CGFloat, bottom: CGFloat) {
    let first = span.characters.location, last = span.characters.upperBound - 1
    let top = first < laidCharacters ? lineFragment(ofCharacter: first).minY : estimatedY(forCharacter: first)
    let bottom =
      last < laidCharacters ? lineFragment(ofCharacter: last).maxY : estimatedY(forCharacter: span.characters.upperBound)
    return (top, bottom)
  }

  /// The block holding `line`, or else the first block after it; `nil` when every built block is above it.
  private func spanIndex(forLine line: Int) -> Int? {
    if spansAreInLineOrder {
      var low = 0, high = spans.count
      while low < high {
        let middle = (low + high) / 2
        if spans[middle].lines.end < line { low = middle + 1 } else { high = middle }
      }
      return low < spans.count ? low : nil
    }
    if let holding = spans.firstIndex(where: { $0.lines.start <= line && line <= $0.lines.end }) { return holding }
    return spans.indices.filter { spans[$0].lines.start > line }.min { spans[$0].lines.start < spans[$1].lines.start }
  }
}

/// Builds a page's text from the top, one unit at a time: a top-level block for the preview, a source line for
/// the raw page. Every paragraph ends with `\n`, so batches can be appended to the page one after another.
@MainActor
protocol PageTextBuilder {
  /// The first source line of the next unit, or `nil` once every unit is built.
  var nextUnitFirstLine: Int? { get }
  /// Padding above the page's first paragraph. TextKit drops space before the first paragraph in a container,
  /// so the page adds this above the text itself.
  var leadingPad: CGFloat { get }
  /// Builds the next unit and returns its last source line. Call only while `nextUnitFirstLine` is not `nil`.
  mutating func appendNextUnit() -> Int
  /// Hands over everything built since the previous call.
  mutating func finishBatch() -> BuiltBatch
}
