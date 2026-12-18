import AppKit
import RexmdDocument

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
  public let theme: Theme
  let typography: Typography
  /// The raw page's widest line, from the content column's left edge to the end of its text (`RawColumns`); nil for
  /// the preview, or when it is not known.
  private var rawTextWidth: CGFloat?
  let storage = NSTextStorage()
  let layoutManager = PageLayoutManager()
  let container: NSTextContainer
  /// The selected characters, drawn highlighted behind the text (Page+Selection.swift); `nil` for none. Redraw the
  /// rects `selectionChangeRects(from:to:)` returns after changing it.
  public var selection: NSRange?
  /// The search for text on the page, and its matches, drawn highlighted behind the text (Page+Find.swift).
  var find = PageFind()
  /// Builds the text: top-level blocks for the preview, source lines for the raw page.
  private var builder: any PageTextBuilder
  private let lineCount: Int
  /// The last source line of any unit in the text.
  private var builtThroughLine = 0
  /// The last source line of units `continueLayout` built that are not in the text yet; `nil` when there are none.
  private var pendingThroughLine: Int?
  /// Every block's characters and source lines, in page order.
  private(set) var spans: [BlockSpan] = []
  /// False when a block comes before one with lower line numbers, as footnote definitions can.
  private var spansAreInLineOrder = true
  /// Every link's characters and destination, in page order (Page+Links.swift). Links in table cells are not recorded.
  public private(set) var links: [PageLink] = []
  /// The characters of the link the pointer is over, drawn underlined; `nil` for none. Redraw the rects
  /// `linkChangeRects(from:to:)` returns after changing it.
  public var hoveredLink: NSRange?
  /// Every attachment's character, in page order, and the summed heights of the attachments up to and including
  /// each. An image or table is one character however tall, so estimates count attachments by these heights and
  /// leave them out of the height per character.
  private var attachmentCharacters: [Int] = []
  private var attachmentHeightsThrough: [CGFloat] = []
  /// Characters before this one are laid out.
  private(set) var laidCharacters = 0
  /// The bottom of the laid-out text, from the top of the text container.
  private(set) var laidHeight: CGFloat = 0
  /// The page position of the text container's top: the top margin, plus room for a decoration that
  /// reaches above the first line, such as the front-matter table's border.
  private(set) var textTop: CGFloat = 0
  /// Characters in one `continueLayout` layout step, adjusted after every step so a step takes about
  /// `stepShare` of the budget. A step's cost is a fixed part, which grows further down the page, plus a part
  /// per character, so the size is found by measuring rather than computed from one rate.
  private var layoutStepCharacters = 1_000
  /// Highlighting results; `nil` for the raw page.
  private let highlights: HighlightStore?
  /// The page's requests carry this, so the store drops those still queued once the page is gone.
  private let highlightOwner = HighlightOwner()
  /// Built code blocks whose tokens were not known when they were built, by a number given when built.
  private var unhighlightedCode: [Int: PageCodeBlock] = [:]
  private var nextCodeNumber = 0
  /// Numbers of code blocks whose tokens have arrived, oldest first.
  private var arrivedCode: [Int] = []
  /// A code block being coloured over several `applyPendingHighlights()` calls, and its next token.
  private var colouring: (number: Int, tokens: [HighlightToken], next: Int)?
  /// Whether `onHighlightsReady` is due again because colours are left to apply.
  private var isHighlightCallScheduled = false
  /// The time one `applyPendingHighlights()` call aims to stay within, and the tokens applied between clock checks.
  private static let highlightBudget = Duration.microseconds(1_500)
  private static let highlightChunk = 256

  /// Called on the main queue when tokens for one of the page's code blocks have arrived; call
  /// `applyPendingHighlights()` then and redraw the rects it returns.
  public var onHighlightsReady: (@MainActor () -> Void)?
  /// Every built code block's box, and every drawn Mermaid diagram's, in page order (Page+CodeScroll.swift). A "code
  /// block" in the sideways-scrolling API counts diagrams too.
  var codeBoxes: [PageCodeBox] = []
  /// How far each code block is scrolled sideways, by its number in page order, in points of the layout (device pixels
  /// over scale times zoom), so a page at another zoom shows the same columns. May exceed a box's scroll range after a
  /// change of width or zoom; drawing and hit-testing clamp it (`codeOffsetPx`).
  var codeOffsetPoints: [Int: Double] = [:]
  /// Offsets carried from another page (`restoreCodeScrollPositions`), by the block's code, for blocks not built yet.
  var carriedCodeOffsets: [String: Double] = [:]
  /// The code block whose sideways indicator shows, and how visible it is (1 to 3, as `FadeTimer` steps it).
  var codeIndicator: (box: Int, step: Int)?
  /// A code box left out of drawing, with its indicator: set only while a diagram's slide background is drawn
  /// (`diagramSlideSource`).
  var hiddenCodeBox: Int?
  /// Every built image's cell, in page order.
  private var imageCells: [ImageAttachmentCell] = []
  /// Characters of images whose decode finished since the last `takeReadyImageRects()`.
  private var finishedImages: [Int] = []

  /// Called on the main queue each time one or more images finished decoding, after being drawn for the first time
  /// with a placeholder; call `takeReadyImageRects()` then and redraw the rects it returns.
  public var onImagesReady: (@MainActor () -> Void)?

  /// Rendered Mermaid diagrams; `nil` for the raw page, and for a preview made without them.
  let diagrams: DiagramStore?
  /// Whether `onDiagramsReady` is due on the main queue.
  private var isDiagramCallScheduled = false
  /// Mermaid diagrams shown as an empty box (`DiagramPlaceholderCell`) while they are read from disk or drawn, still
  /// waiting, in page order.
  private(set) var pendingDiagrams: [PendingDiagram] = []
  var pendingDiagramCount: Int { pendingDiagrams.count }

  /// Called on the main queue, once for any number arriving together, when diagrams this page shows as an empty box
  /// while they are drawn have their results. The page does not change: make it again to show them. A diagram's
  /// drawing, or its source when it cannot be drawn, may change the height of its block, so the place shown is kept
  /// as when the file changes.
  public var onDiagramsReady: (@MainActor () -> Void)?

  /// Source lines built when the page is made.
  private static let initialLines = 2_000
  /// Source lines built at a time once layout reaches the end of the built text.
  private static let batchLines = 100
  /// Characters laid out at a time by `ensureLayout(throughY:)`.
  private static let layoutChunk = 1_000
  /// Bounds on `layoutStepCharacters`.
  private static let layoutStepRange = 100...50_000
  /// Source lines `continueLayout` builds before adding them to the text in one edit. Every edit of the text, like
  /// every layout call, makes TextKit walk all the laid-out lines to measure the space they use, so its cost grows
  /// with the laid-out text: few large edits keep that cost low.
  private static let appendLines = 1_000
  /// The share of a `continueLayout` budget one step aims to take, leaving room for variation. Each layout step costs a
  /// fixed part that grows with the laid-out text (see `appendLines`), so the larger the steps, the less that part
  /// adds up to over the page.
  private static let stepShare = 0.7
  /// Slack, in pixels or lines, for floating-point rounding when mapping positions back to lines.
  private static let tolerance: CGFloat = 0.001

  /// The document rendered: headings, lists, code boxes, tables and images.
  ///
  /// `initialLines` source lines are built at once (2,000 by default); fewer make the page sooner, as when the pane's
  /// width keeps changing and a page is made for each width. The rest is built as layout reaches it either way.
  ///
  /// Mermaid diagrams are drawn from `diagrams`; without it they show as code. A diagram not drawn yet shows as an empty box
  /// and is asked for; `onDiagramsReady` is called once results arrive, and a page made again then shows them.
  public convenience init(
    preview document: Document, theme: Theme, metrics: LayoutMetrics, images: any ImageProviding,
    highlights: HighlightStore, diagrams: DiagramStore? = nil, initialLines: Int? = nil
  ) {
    let typography = Typography(metrics: metrics)
    self.init(
      kind: .preview, theme: theme, typography: typography, lineCount: document.lineCount,
      builder: AttributedBuilder(
        blocks: document.blocks, theme: theme, typography: typography, images: images, highlights: highlights,
        diagrams: diagrams),
      highlights: highlights, diagrams: diagrams, initialLines: initialLines)
  }

  /// The document's source as written: one monospaced paragraph per source line, numbered in a gutter on the left
  /// and coloured by the block holding it. Every source line is its own unit, so line positions are exact once laid out.
  public convenience init(raw document: Document, theme: Theme, metrics: LayoutMetrics, initialLines: Int? = nil) {
    let typography = Typography(metrics: metrics, raw: true)
    self.init(
      kind: .raw, theme: theme, typography: typography, lineCount: document.lineCount,
      builder: RawBuilder(document: document, theme: theme, typography: typography), initialLines: initialLines)
    let regular = typography.font(size: typography.codeSize, bold: false, italic: false, monospaced: true)
    let bold = typography.font(size: typography.codeSize, bold: true, italic: false, monospaced: true)
    if let widest = RawColumns.widestLine(of: Array(document.source.utf8), fonts: [regular, bold]) {
      rawTextWidth =
        RawColumns.textX(lineCount: document.lineCount, font: regular, gutterGap: typography.gutterGap) + widest
    }
  }

  private init(
    kind: PageKind, theme: Theme, typography: Typography, lineCount: Int, builder: any PageTextBuilder,
    highlights: HighlightStore? = nil, diagrams: DiagramStore? = nil, initialLines: Int? = nil
  ) {
    self.kind = kind
    self.theme = theme
    self.typography = typography
    self.lineCount = lineCount
    self.builder = builder
    self.highlights = highlights
    self.diagrams = diagrams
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
    build(startingAtOrBefore: max(1, initialLines ?? Self.initialLines), until: nil)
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

  /// The page's columns that anything is ever drawn in, in pixels from its left edge: the preview's content column with
  /// a margin either side (`drawnColumns(widthPx:contentX:contentWidth:marginPx:)`); the raw page's from its left edge
  /// through its widest line, the mark a selection draws past a line's end and the right margin
  /// (`rawDrawnColumns`), or its whole width when that line is not known. Every other pixel of the page is its
  /// background, so a picture of the page needs only these columns.
  public var drawnColumns: Range<Int> {
    let widthPx = max(1, Int(typography.widthPx))
    guard kind == .preview else {
      return rawDrawnColumns(
        widthPx: widthPx, contentX: typography.contentX, contentWidth: typography.contentWidth,
        textWidth: rawTextWidth, endPx: typography.px(4) + typography.rawMarginRight)
    }
    return RexmdLayout.drawnColumns(
      widthPx: widthPx, contentX: Int(typography.contentX), contentWidth: Int(typography.contentWidth.rounded(.up)),
      marginPx: Int(typography.margin.rounded(.up)))
  }

  /// Every page position above this one is exact and will not change. Equals `heightPx` once
  /// `isLayoutComplete`.
  public var laidOutHeightPx: CGFloat {
    isLayoutComplete ? CGFloat(heightPx) : textTop + laidHeight
  }

  public var isLayoutComplete: Bool {
    isFullyBuilt && laidCharacters >= storage.length
  }

  /// Whether every unit is built and in the text, so the text is whole though perhaps not laid out.
  public var isFullyBuilt: Bool { builder.nextUnitFirstLine == nil && pendingThroughLine == nil }

  /// Builds more of the text, without laying it out, for about `budget`: units are built until the budget is spent and
  /// added to the text once `appendLines` source lines of them wait or none is left. Returns true once the text is whole.
  /// For copying a selection that runs past the built text without blocking the run loop.
  @discardableResult public func continueBuilding(budget: Duration) -> Bool {
    let deadline = ContinuousClock().now.advanced(by: budget)
    if builder.nextUnitFirstLine != nil { buildUnits(startingAtOrBefore: nil, until: deadline) }
    if let pending = pendingThroughLine, builder.nextUnitFirstLine == nil || pending - builtThroughLine >= Self.appendLines {
      appendBuiltUnits()
    }
    return isFullyBuilt
  }

  /// Lays out the page from the top until the text reaches page position `y`, or to the end for `.infinity`.
  /// Runs synchronously with no time bound; a target far below the laid-out part costs layout of everything
  /// above it (about 0.9 s for a 50,000-line document).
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

  /// Builds and lays out more of the page within `budget`. A step lays out text, builds units, or adds the built units
  /// to the text once `appendLines` source lines of them are waiting or none is left to build. A layout step is sized
  /// from earlier ones to take about 70 % of the budget and a build step stops there, and another step starts only
  /// while twice the last step's time is left, so a call usually makes one step and stays within the budget unless a
  /// step costs more than expected. The first step always runs, and a single top-level block is never split, so one
  /// very large block can still overrun. An append step is not sized to the budget: it adds all `appendLines` source
  /// lines at once, measured at 1.9 to 6.2 ms on large.md, so a call that appends overruns a 1.5 ms budget. Returns
  /// true when the page is complete.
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
      } else if let pending = pendingThroughLine,
        builder.nextUnitFirstLine == nil || pending - builtThroughLine >= Self.appendLines
      {
        appendBuiltUnits()
      } else {
        buildUnits(startingAtOrBefore: nil, until: started.advanced(by: .seconds(target)))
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
  /// Exact for `y` in a block laid out whole, above `laidOutHeightPx`. Inside a block that crosses `laidOutHeightPx`,
  /// or below it, an estimate that changes as layout proceeds.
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
  /// context's origin. Fills `rect` with the background, then draws block decorations, search matches, the selection, text, and the
  /// sideways indicator of a code block being scrolled. Code is drawn at its block's sideways offset, cut off at the
  /// box's padding. With `fillsBackground` false the fill is left out, for a context whose pixels in `rect` already
  /// are the background (`TileRasterizer.backgroundPattern`).
  ///
  /// The context must already be flipped: its user space has the origin at its top-left corner and y increasing
  /// downward. `draw` only translates by `-rect.origin`.
  ///
  /// Lays out synchronously, with no time bound, through `rect.maxY`. A `rect` far below `laidOutHeightPx` costs
  /// layout of everything above it, about 0.9 s for a 50,000-line document; lay out ahead with
  /// `continueLayout(budget:)` to avoid that.
  public func draw(rect: CGRect, in context: CGContext, fillsBackground: Bool = true) {
    ensureLayout(throughY: Double(rect.maxY))
    context.saveGState()
    defer { context.restoreGState() }
    context.translateBy(x: -rect.minX, y: -rect.minY)
    context.clip(to: rect)
    if fillsBackground {
      context.setFillColor(theme.background.cgColor)
      context.fill(rect)
    }

    let origin = CGPoint(x: typography.contentX, y: textTop)
    let glyphs = layoutManager.glyphRange(
      forBoundingRectWithoutAdditionalLayout: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
    guard glyphs.length > 0 else { return }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
    drawFindMatches(in: context, glyphs: glyphs, origin: origin)
    drawSelection(in: context, glyphs: glyphs, origin: origin)
    drawText(glyphs, origin: origin, rect: rect, in: context)
    drawHoveredLink(in: context, glyphs: glyphs, origin: origin)
  }

  // MARK: Highlighting

  /// Re-applies colours for code blocks whose tokens have arrived. Returns the page-coordinate rects that changed.
  ///
  /// Only colours change, never layout, so every position stays as it was. A rect covers the laid-out lines of a
  /// code block that received colours, across the content column; parts not laid out yet are not drawn yet either.
  ///
  /// Only blocks whose tokens have arrived are looked at, each as its tokens arrive. A call stops after about
  /// 1.5 ms, possibly part-way through a block; `onHighlightsReady` is then called again on the main queue, so the
  /// caller applies the rest in later calls.
  public func applyPendingHighlights() -> [CGRect] {
    guard let highlights else { return [] }
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: Self.highlightBudget)
    var rects: [CGRect] = []
    while clock.now < deadline {
      guard colouring != nil || startColouringNextArrivedCode(highlights),
        let current = colouring, let code = unhighlightedCode[current.number]
      else {
        colouring = nil
        break
      }
      let end = min(current.tokens.count, current.next + Self.highlightChunk)
      // Temporary attributes change drawing only. Changing the text storage's colours would invalidate the
      // layout of the code's lines, which would then be laid out again.
      AttributedBuilder.forEachHighlight(
        current.tokens[current.next..<end], codeStart: code.characters.location, codeLength: code.characters.length,
        theme: theme
      ) { range, color in
        layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
      }
      if end == current.tokens.count {
        colouring = nil
        unhighlightedCode[current.number] = nil
      } else {
        colouring?.next = end
      }
      if let rect = laidOutRect(of: code.characters), !rects.contains(rect) { rects.append(rect) }
    }
    if colouring != nil || !arrivedCode.isEmpty { scheduleHighlightCall() }
    return rects
  }

  /// Takes the next arrived block with tokens as `colouring`, or returns false when none is left. A block with no
  /// tokens is done; one whose tokens were dropped from the store's cache before they were applied is asked for again.
  private func startColouringNextArrivedCode(_ highlights: HighlightStore) -> Bool {
    while !arrivedCode.isEmpty {
      let number = arrivedCode.removeFirst()
      guard let code = unhighlightedCode[number] else { continue }
      guard let tokens = highlights.tokens(language: code.language, code: code.text) else {
        requestHighlight(number: number, code: code)
        continue
      }
      guard !tokens.isEmpty else {
        unhighlightedCode[number] = nil
        continue
      }
      colouring = (number, tokens, 0)
      return true
    }
    return false
  }

  private func requestHighlight(number: Int, code: PageCodeBlock) {
    highlights?.request(language: code.language, code: code.text, owner: highlightOwner) { [weak self] in
      guard let self else { return }
      arrivedCode.append(number)
      onHighlightsReady?()
    }
  }

  /// Calls `onHighlightsReady` on the main queue soon, once however often this is called before then.
  private func scheduleHighlightCall() {
    guard !isHighlightCallScheduled else { return }
    isHighlightCallScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      isHighlightCallScheduled = false
      onHighlightsReady?()
    }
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
  func imageRect(at character: Int) -> CGRect? {
    guard let cell = layoutManager.textStorage?.attribute(.attachment, at: character, effectiveRange: nil)
      .flatMap({ ($0 as? NSTextAttachment)?.attachmentCell as? ImageAttachmentCell })
    else { return nil }
    return attachmentRect(at: character, cell: cell)
  }

  /// The page rects of the boxes diagrams wait in while they are drawn (`DiagramPlaceholderCell`), for those laid out,
  /// in page order.
  public func pendingDiagramRects() -> [CGRect] {
    pendingDiagrams.compactMap { pending in
      guard pending.character < laidCharacters,
        let cell = storage.attribute(.attachment, at: pending.character, effectiveRange: nil)
          .flatMap({ ($0 as? NSTextAttachment)?.attachmentCell as? DiagramPlaceholderCell })
      else { return nil }
      return attachmentRect(at: pending.character, cell: cell)
    }
  }

  /// The page rect of attachment `cell` at `character`, which is laid out.
  private func attachmentRect(at character: Int, cell: NSTextAttachmentCell) -> CGRect {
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
  func laidOutRect(of characters: NSRange) -> CGRect? {
    let last = min(characters.upperBound, laidCharacters) - 1
    guard characters.length > 0, last >= characters.location else { return nil }
    let top = lineFragment(ofCharacter: characters.location).minY, bottom = lineFragment(ofCharacter: last).maxY
    return CGRect(x: typography.contentX, y: textTop + top, width: typography.contentWidth, height: bottom - top)
  }

  // MARK: Building

  /// Builds units not built yet, at least one while any is left, while they start at or before `line` (all when `nil`)
  /// and the clock is before `deadline`, then appends them to the text with any built earlier.
  private func build(startingAtOrBefore line: Int?, until deadline: ContinuousClock.Instant?) {
    guard !isFullyBuilt else { return }
    if builder.nextUnitFirstLine != nil { buildUnits(startingAtOrBefore: line, until: deadline) }
    appendBuiltUnits()
  }

  /// Builds units not built yet, at least one, while they start at or before `line` (all when `nil`) and the clock is
  /// before `deadline`. Call only while a unit is left. They join the text at the next `appendBuiltUnits()`.
  private func buildUnits(startingAtOrBefore line: Int?, until deadline: ContinuousClock.Instant?) {
    let clock = ContinuousClock()
    repeat {
      pendingThroughLine = max(pendingThroughLine ?? 0, builder.appendNextUnit())
    } while builder.nextUnitFirstLine.map({ next in line.map { next <= $0 } ?? true }) ?? false
      && deadline.map({ clock.now < $0 }) ?? true
  }

  /// Appends every unit built since the last call to the text, in one edit.
  private func appendBuiltUnits() {
    guard let pending = pendingThroughLine else { return }
    builtThroughLine = max(builtThroughLine, pending)
    pendingThroughLine = nil
    let batch = builder.finishBatch()
    if spansAreInLineOrder, let previous = spans.last, let next = batch.spans.first {
      spansAreInLineOrder = next.lines.start >= previous.lines.end
    }
    if spansAreInLineOrder {
      spansAreInLineOrder = zip(batch.spans, batch.spans.dropFirst()).allSatisfy { $1.lines.start >= $0.lines.end }
    }
    spans += batch.spans
    links += batch.links
    codeBoxes += batch.codeBoxes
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
    applyCarriedCodeOffsets(from: codeBoxes.count - batch.codeBoxes.count)
    for code in batch.unhighlightedCode where highlights != nil {
      let number = nextCodeNumber
      nextCodeNumber += 1
      unhighlightedCode[number] = code
      requestHighlight(number: number, code: code)
    }
    for pending in batch.pendingDiagrams {
      pendingDiagrams.append(pending)
      diagrams?.request(pending.key, owner: highlightOwner) { [weak self] in self?.diagramArrived(pending.character) }
    }
  }

  /// Whether a diagram waiting to be drawn whose box starts above page position `y` is being read from disk, so it is
  /// likely to arrive in a few milliseconds. Never lays out: below the laid-out part, positions are estimates.
  public func isReadingDiagram(aboveY y: Double) -> Bool {
    guard let diagrams else { return false }
    return pendingDiagrams.contains { pending in
      guard diagrams.isReading(pending.key) else { return false }
      let top =
        pending.character < laidCharacters
        ? lineFragment(ofCharacter: pending.character).minY : estimatedY(forCharacter: pending.character)
      return Double(textTop + top) < y
    }
  }

  private func diagramArrived(_ character: Int) {
    pendingDiagrams.removeAll { $0.character == character }
    guard !isDiagramCallScheduled else { return }
    isDiagramCallScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      isDiagramCallScheduled = false
      onDiagramsReady?()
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

  func lineFragment(ofCharacter character: Int) -> CGRect {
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

  /// The source line `character` is shown for: its block's first line, plus the share of the block's lines the character
  /// is through the block's text (exact on the raw page, where a block is one line). Nil when there is no text.
  public func sourceLine(ofCharacter character: Int) -> Int? {
    guard !spans.isEmpty else { return nil }
    var low = 0, high = spans.count
    while low < high {
      let middle = (low + high) / 2
      if spans[middle].characters.upperBound <= character { low = middle + 1 } else { high = middle }
    }
    let span = spans[min(low, spans.count - 1)]
    let lineCount = span.lines.end - span.lines.start + 1
    guard span.characters.length > 0, character > span.characters.location else { return span.lines.start }
    let through = Double(min(character, span.characters.upperBound) - span.characters.location) / Double(span.characters.length)
    return span.lines.start + min(lineCount - 1, Int(through * Double(lineCount)))
  }

  /// The first character shown for source line `line`: where `sourceLine(ofCharacter:)` maps back to it, or the block's
  /// start. Nil while the line's block is not built; the end of the text for a line past the last block of a whole page.
  public func character(atSourceLine line: Int) -> Int? {
    guard let index = spanIndex(forLine: line) else { return isFullyBuilt ? storage.length : nil }
    let span = spans[index]
    let lineCount = span.lines.end - span.lines.start + 1
    guard line > span.lines.start else { return span.characters.location }
    let share = Double(min(line - span.lines.start, lineCount)) / Double(lineCount)
    return span.characters.location + Int(share * Double(span.characters.length))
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
