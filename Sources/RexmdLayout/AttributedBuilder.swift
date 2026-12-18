import AppKit
import RexmdDocument
import RexmdTerminal

/// A block's characters on the page and the source lines it came from.
struct BlockSpan {
  var characters: NSRange
  var lines: LineRange
}

/// A link's characters on the page and where it points, as written in the Markdown.
public struct PageLink: Equatable, Sendable {
  public var characters: NSRange
  public var destination: String

  public init(characters: NSRange, destination: String) {
    self.characters = characters
    self.destination = destination
  }
}

/// An attachment's character on the page and the height of the image or table it draws.
struct PageAttachment {
  var character: Int
  var height: CGFloat
  /// The cell, when the attachment is an image.
  var image: ImageAttachmentCell?
}

/// A code block's code on the page, for colouring once its tokens arrive.
struct PageCodeBlock {
  /// The code's characters, without the newline that ends its last line; a token's offset counts from `location`.
  var characters: NSRange
  var language: String
  var text: String
}

/// A code block's box on the page, which scrolls sideways when its widest line does not fit (Page+CodeScroll.swift). A
/// drawn Mermaid diagram has a box too, so that one wider than the column scrolls sideways the same way.
struct PageCodeBox {
  /// The box's decoration: its characters (every line of the code, each with its newline; for a diagram, its picture
  /// and the newline after it) and its left edge.
  var decoration: BlockDecoration
  /// The width of the code's widest line, or of the diagram's picture, measured when built, so a box's scroll range
  /// needs no layout.
  var textWidth: CGFloat
  /// Set for a drawn Mermaid diagram.
  var diagram: PageDiagram?
  /// The code as written, when the page shows it otherwise (tabs expanded, controls as symbols); `nil` when the page
  /// shows it as written.
  var source: String?

  var characters: NSRange { decoration.range }
}

/// A drawn Mermaid diagram on the page.
struct PageDiagram {
  /// What it was drawn from, and at which scale: the page's device pixels per point.
  var key: DiagramKey
  /// Its natural size in points.
  var naturalSize: CGSize
  /// Its number among the document's Mermaid blocks, drawn or not, in document order (`MermaidDiagram.sources`).
  var ordinal: Int
}

/// Text built since the previous batch, with the spans, links and attachments in it. Ranges and characters count
/// from the page's first character.
struct BuiltBatch {
  var text: NSAttributedString
  var spans: [BlockSpan]
  var links: [PageLink]
  /// In page order.
  var attachments: [PageAttachment] = []
  /// Code blocks with a language whose tokens were not known yet when they were built, in page order.
  var unhighlightedCode: [PageCodeBlock] = []
  /// Every code block's box, in page order.
  var codeBoxes: [PageCodeBox] = []
  /// Mermaid diagrams shown as an empty box (`DiagramPlaceholderCell`) because their result was not known yet when they
  /// were built, in page order.
  var pendingDiagrams: [PendingDiagram] = []
}

/// A Mermaid diagram waiting to be drawn: what it is drawn from, and the character of the box it waits in.
struct PendingDiagram {
  var key: DiagramKey
  var character: Int
}

/// Turns blocks into styled text for the preview page, one top-level block at a time.
///
/// Every paragraph ends with `\n`, so batches can be appended to the page one after another. Each kind of
/// block is built by its own function, called from `appendBlock(_:_:)`.
@MainActor
struct AttributedBuilder: PageTextBuilder {
  private let theme: Theme
  private let typography: Typography
  private let images: any ImageProviding
  private let highlights: HighlightStore
  /// Rendered Mermaid diagrams; without it a diagram shows as its code.
  private let diagrams: DiagramStore?
  /// Top-level blocks not built yet.
  private var pending: ArraySlice<Block>

  private var output = NSMutableAttributedString()
  /// Characters handed out in earlier batches.
  private var offset = 0
  private var spans: [BlockSpan] = []
  private var links: [PageLink] = []
  private var attachments: [PageAttachment] = []
  private var unhighlightedCode: [PageCodeBlock] = []
  private var codeBoxes: [PageCodeBox] = []
  private var pendingDiagrams: [PendingDiagram] = []
  /// Mermaid blocks built so far, drawn or not.
  private var diagramCount = 0
  /// The width of one printable ASCII character in code, measured once.
  private var codeAdvance: CGFloat?
  /// Paragraphs of the top-level block being built, with ranges in `output`.
  private var paragraphs: [(range: NSRange, spec: ParagraphSpec)] = []
  /// Padding of decorated blocks that have started but have no paragraph yet.
  private var pendingPadBefore: CGFloat = 0
  /// A list marker or footnote number waiting for the first paragraph of its item.
  private var pendingMarker: Marker?
  /// A drawn list marker and the character, in `output`, of the paragraph it marks, decorated once that paragraph ends.
  private var markerToDecorate: (marker: ListMarker, x: CGFloat, character: Int)?
  /// Footnote numbers by label, from `FootnoteNumbering`.
  private let footnoteNumbers: [String: Int]
  /// Whether the rule above the footnotes is built.
  private var hasFootnoteRule = false
  /// Whether a chip's content is being built, so code inside a key stays part of the key.
  private var isBuildingChip = false
  /// Whether a link's content is being built, so a link inside it is part of it: links never nest.
  private var isBuildingLink = false
  /// How many inline HTML tag pairs hold the inlines being built (`InlineHTML.maxDepth`).
  private var htmlDepth = 0
  /// Wrapper tags left open by the top-level HTML blocks built so far, as `<div align="center">` before Markdown.
  private var htmlFrames: [HTMLBlock.Frame] = []
  /// Padding above the page's first paragraph. TextKit drops space before the first paragraph in a
  /// container, so the page adds this above the text itself.
  private(set) var leadingPad: CGFloat = 0
  private var attributesCache: [TextStyle: [NSAttributedString.Key: Any]] = [:]
  private var paragraphStyleCache: [ParagraphSpec: NSParagraphStyle] = [:]

  init(
    blocks: [Block], theme: Theme, typography: Typography, images: any ImageProviding, highlights: HighlightStore,
    diagrams: DiagramStore? = nil
  ) {
    pending = blocks[...]
    self.theme = theme
    self.typography = typography
    self.images = images
    self.highlights = highlights
    self.diagrams = diagrams
    footnoteNumbers = FootnoteNumbering.numbers(for: blocks)
  }

  var nextUnitFirstLine: Int? { pending.first?.lines.start }

  /// Builds the next top-level block.
  mutating func appendNextUnit() -> Int {
    let block = pending.removeFirst()
    paragraphs.removeAll(keepingCapacity: true)
    appendBlock(
      block,
      Context(
        indent: 0, color: theme.foreground, gap: typography.blockGap, listDepth: 0, textSize: typography.bodySize))
    return block.lines.end
  }

  /// Hands over everything built since the previous call.
  mutating func finishBatch() -> BuiltBatch {
    let batch = BuiltBatch(
      text: output, spans: spans, links: links, attachments: attachments, unhighlightedCode: unhighlightedCode,
      codeBoxes: codeBoxes, pendingDiagrams: pendingDiagrams)
    offset += output.length
    output = NSMutableAttributedString()
    spans = []
    links = []
    attachments = []
    unhighlightedCode = []
    codeBoxes = []
    pendingDiagrams = []
    paragraphs = []
    return batch
  }

  // MARK: Blocks

  private mutating func appendBlock(_ block: Block, _ context: Context) {
    switch block.kind {
    case .heading(let level, let content, _): appendHeading(level: level, content: content, lines: block.lines, context)
    case .paragraph(let content): appendParagraph(content, lines: block.lines, context)
    case .codeBlock(let language, let text):
      if let diagrams, MermaidDiagram.isDiagram(language: language) {
        appendDiagram(text, lines: block.lines, context, diagrams: diagrams)
      } else {
        appendCodeBox(text, language: language, lines: block.lines, context)
      }
    case .blockQuote(let blocks): appendQuote(blocks, context)
    case .alert(let kind, let blocks): appendAlert(kind, blocks: blocks, lines: block.lines, context)
    case .list(let ordered, let start, let items): appendList(ordered: ordered, start: start, items: items, context)
    case .table(let table): appendTable(table, lines: block.lines, context)
    case .thematicBreak: appendRule(lines: block.lines, context)
    case .footnoteDefinition(let label, let blocks): appendFootnoteDefinition(label, blocks: blocks, lines: block.lines, context)
    case .frontMatter(let entries): appendFrontMatter(entries, lines: block.lines, context)
    case .html(let html): appendHTML(html, lines: block.lines, context)
    }
  }

  private mutating func appendHeading(level: Int, content: [Inline], lines: LineRange, _ context: Context) {
    let style = TextStyle(size: typography.headingSize(level: level), color: context.color, bold: true)
    let start = output.length
    var spec = beginParagraph(context)
    spec.spaceBefore = typography.headingSpaceBefore(level: level)
    spec.isCentred = isCentringMarkdown(context)
    appendInlines(content, style)
    endParagraph(start: start, spec: spec, newlineStyle: style, lines: lines)
  }

  /// A paragraph of only images and links around images, apart from spaces and line breaks, shows the images;
  /// any other paragraph shows its images' alt text. A paragraph whose HTML shows nothing, as `<a name="x"></a>`, is
  /// left out, so it takes no space.
  private mutating func appendParagraph(_ content: [Inline], lines: LineRange?, _ context: Context) {
    let style = TextStyle(size: context.textSize, color: context.color)
    let start = output.length
    let padBefore = pendingPadBefore, hasMarker = pendingMarker != nil, linkCount = links.count
    var spec = beginParagraph(context)
    spec.isCentred = isCentringMarkdown(context)
    if Self.isPicturesOnly(content) {
      appendPictures(content, style, context)
    } else {
      appendInlines(content, style)
    }
    let added = NSRange(location: start, length: output.length - start)
    if !hasMarker, content.contains(where: { if case .html = $0 { true } else { false } }),
      output.mutableString.substring(with: added).allSatisfy(\.isWhitespace)
    {
      output.deleteCharacters(in: added)
      links.removeSubrange(linkCount...)
      pendingPadBefore = padBefore
      return
    }
    endParagraph(start: start, spec: spec, newlineStyle: style, lines: lines)
  }

  /// Whether Markdown paragraphs and headings built in `context` are centred: at the top level, inside an HTML wrapper
  /// with `align="center"` that an earlier HTML block opened, as GitHub centres them.
  private func isCentringMarkdown(_ context: Context) -> Bool {
    isTopLevel(context) && htmlFrames.contains { $0.isCentred }
  }

  /// Whether `context` is that of a top-level block: not in a quote, a list or a footnote.
  private func isTopLevel(_ context: Context) -> Bool {
    context.indent == 0 && context.listDepth == 0
  }

  /// Images, links around images, and the spaces between them, from a paragraph that `isPicturesOnly`. Links are
  /// recorded like links in text.
  private mutating func appendPictures(_ content: [Inline], _ style: TextStyle, _ context: Context) {
    for inline in content {
      switch inline {
      case .image(let source, let alt):
        appendImage(source: source, alt: alt, style, context)
      case .link(let destination, let children):
        let start = output.length
        appendPictures(children, style, context)
        links.append(PageLink(characters: NSRange(location: offset + start, length: output.length - start), destination: destination))
      default:
        appendInlines([inline], style)
      }
    }
  }

  /// The image at its natural size, scaled down to fit the content column; its alt text in `muted` when the
  /// source yields no image.
  ///
  /// With a `SizingImageProviding` provider, building reads only the file's header: the cell decodes the image, at
  /// the size it is shown, when it is first drawn. Any other provider's `image(source:)` is called here, and the
  /// cell resamples what it returns when first drawn.
  private mutating func appendImage(source: String, alt: String, _ style: TextStyle, _ context: Context) {
    let alt = DisplayText.prose(alt)
    var muted = style
    muted.color = theme.muted.packed
    let natural: CGSize?, decode: (CGSize) -> @Sendable () -> CGImage?
    if let sizing = images as? any SizingImageProviding {
      natural = sizing.naturalSize(source: source)
      decode = { size in { sizing.image(source: source, pixelSize: size) } }
    } else {
      let picture = images.image(source: source)
      natural = picture.map { CGSize(width: $0.width, height: $0.height) }
      decode = { _ in { picture } }
    }
    guard let natural else {
      append(alt, muted)
      return
    }
    let size = ImageAttachmentCell.displaySize(
      natural: natural, pixelsPerPoint: typography.px(1), maximumWidth: typography.contentWidth - context.indent)
    let cell = ImageAttachmentCell(
      size: size, placeholder: theme.codeBackground.cgColor,
      alt: NSAttributedString(string: alt, attributes: attributes(muted)), decode: decode(size))
    appendAttachment(cell, style)
  }

  /// Whether `content` holds at least one image and otherwise only links whose content is the same, spaces and
  /// line breaks, as a row of README badges does.
  private static func isPicturesOnly(_ content: [Inline]) -> Bool {
    var hasImage = false
    for inline in content {
      switch inline {
      case .image: hasImage = true
      case .link(_, let children):
        guard isPicturesOnly(children) else { return false }
        hasImage = true
      case .softBreak, .lineBreak: continue
      case .text(let text) where text.allSatisfy(\.isWhitespace): continue
      default: return false
      }
    }
    return hasImage
  }

  /// A code block: monospaced lines in a rounded, outlined box, not wrapped. A line wider than the box is cut off at
  /// the box's padding when drawn, and the box scrolls sideways (Page+CodeScroll.swift). The code is shown as
  /// `shownCode(_:)` makes it, and highlighted as shown; the copy button copies it as written.
  private mutating func appendCodeBox(_ source: String, language: String?, lines: LineRange, _ context: Context) {
    flushMarker(context)
    let block = beginDecoratedBlock(padding: typography.codePaddingY)
    let style = TextStyle(size: typography.codeSize, color: theme.foreground, monospaced: true)
    let text = Self.shownCode(source)
    var textWidth: CGFloat = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let start = output.length
      var spec = beginParagraph(context)
      spec.firstLineIndent = context.indent + typography.codePaddingX
      spec.headIndent = spec.firstLineIndent
      spec.tailIndent = -typography.codePaddingX
      spec.clips = true
      spec.gap = 0
      append(String(line), style)
      textWidth = max(textWidth, codeLineWidth(line, style))
      endParagraph(start: start, spec: spec, newlineStyle: style, lines: nil)
    }
    recordSpan(from: block.start, lines: lines)
    // The code's lines, each ended by `\n`, start at `block.start`, so a token's UTF-16 offset in `text` is its
    // offset from there.
    if let language, !text.isEmpty {
      let codeLength = (text as NSString).length
      if let tokens = highlights.tokens(language: language, code: text) {
        let built = output
        Self.forEachHighlight(tokens, codeStart: block.start, codeLength: codeLength, theme: theme) { range, color in
          built.addAttribute(.foregroundColor, value: color, range: range)
        }
      } else {
        unhighlightedCode.append(
          PageCodeBlock(
            characters: NSRange(location: offset + block.start, length: codeLength), language: language, text: text))
      }
    }
    setTrailingGap(context.gap)
    let decoration = finishDecoratedBlock(
      block, style: .codeBox(fill: theme.codeBackground.cgColor, border: theme.border.cgColor),
      padding: typography.codePaddingY, indent: context.indent)
    if let decoration {
      codeBoxes.append(PageCodeBox(decoration: decoration, textWidth: textWidth, source: text == source ? nil : source))
    }
  }

  /// A Mermaid diagram: once drawn, its picture at its natural size, centred in the column when it fits and otherwise
  /// at the column's left edge, cut off at its right edge and scrolling sideways in a box of its own as a wide code
  /// block does; until then an empty box in the code background, of the drawing's size when an earlier drawing of the
  /// source gave it and of an estimate otherwise, recorded in `pendingDiagrams`; when it cannot be drawn, its code with
  /// a one-line note under it saying why.
  private mutating func appendDiagram(_ text: String, lines: LineRange, _ context: Context, diagrams: DiagramStore) {
    let key = DiagramKey(source: text, colors: DiagramColors(theme), scale: typography.px(1))
    let ordinal = diagramCount
    diagramCount += 1
    let result = diagrams.result(for: key)
    if result == nil {
      appendDiagramPlaceholder(key, size: diagrams.naturalSize(of: text), lines: lines, context)
      return
    }
    if case .image(let image, let natural) = result {
      flushMarker(context)
      let style = TextStyle(size: context.textSize, color: context.color)
      let start = output.length
      var spec = beginParagraph(context)
      let size = MermaidDiagram.displaySize(
        natural: natural, pixelsPerPoint: typography.px(1),
        bitmap: CGSize(width: image.width, height: image.height))
      let column = typography.contentWidth - context.indent
      // A picture wider than the column starts at its left edge and runs past its right one, as a long code line does.
      if size.width <= column { spec.isCentred = true } else { spec.clips = true }
      let picture = SendableImage(image)
      let cell = ImageAttachmentCell(
        size: size, placeholder: theme.codeBackground.cgColor, alt: NSAttributedString(), decode: { picture.image })
      appendAttachment(cell, style)
      endParagraph(start: start, spec: spec, newlineStyle: style, lines: lines)
      let characters = NSRange(location: offset + start, length: output.length - start)
      codeBoxes.append(
        PageCodeBox(
          decoration: BlockDecoration(style: .diagram, range: characters, indent: context.indent, topInset: 0, bottomInset: 0),
          textWidth: size.width, diagram: PageDiagram(key: key, naturalSize: natural, ordinal: ordinal)))
      return
    }
    // No language: highlight.js has no Mermaid grammar.
    appendCodeBox(text, language: nil, lines: lines, context)
    guard let result, let note = MermaidDiagram.note(for: result) else { return }
    let style = TextStyle(size: typography.codeSize, color: theme.muted)
    let start = output.length
    var spec = beginParagraph(context)
    spec.clips = true
    append(note, style)
    endParagraph(start: start, spec: spec, newlineStyle: style, lines: nil)
  }

  /// The box a diagram waits in: `natural` points (its size when drawn before), or `MermaidDiagram.estimatedSize`,
  /// sized as the picture would be and no wider than the column, centred, with nothing in it.
  private mutating func appendDiagramPlaceholder(
    _ key: DiagramKey, size natural: CGSize?, lines: LineRange, _ context: Context
  ) {
    flushMarker(context)
    let points = natural ?? MermaidDiagram.estimatedSize(of: key.source)
    let pixels = MermaidDiagram.displaySize(
      natural: points, pixelsPerPoint: typography.px(1),
      bitmap: CGSize(width: points.width * typography.px(1), height: points.height * typography.px(1)))
    let column = typography.contentWidth - context.indent
    let style = TextStyle(size: context.textSize, color: context.color)
    let start = output.length
    var spec = beginParagraph(context)
    spec.isCentred = true
    pendingDiagrams.append(PendingDiagram(key: key, character: offset + output.length))
    appendAttachment(
      DiagramPlaceholderCell(
        size: CGSize(width: max(1, min(pixels.width, column.rounded(.down))), height: pixels.height),
        fill: theme.codeBackground.cgColor, cornerRadius: typography.codeCornerRadius),
      style)
    endParagraph(start: start, spec: spec, newlineStyle: style, lines: lines)
  }

  /// How wide a line of code is drawn: printable ASCII at the font's one advance per character, anything else (other
  /// scripts, emoji) measured.
  private mutating func codeLineWidth(_ line: Substring, _ style: TextStyle) -> CGFloat {
    if line.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
      let advance = codeAdvance ?? NSAttributedString(string: "0", attributes: attributes(style)).size().width
      codeAdvance = advance
      return CGFloat(line.utf8.count) * advance
    }
    return NSAttributedString(string: String(line), attributes: attributes(style)).size().width
  }

  /// Columns between tab stops in code and raw HTML, as in the raw page.
  private static let tabColumns = 4

  /// Code or raw HTML as the page shows it: each line's tabs expanded to spaces up to the next multiple of `tabColumns`
  /// columns, counting a Unicode scalar as a column, as the raw page does (a tab TextKit places itself collapses once
  /// it is past the box's right edge), and controls as `DisplayText.code` shows them.
  static func shownCode(_ code: String) -> String {
    guard code.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F || $0 == 0xC2 || $0 == 0xE2 }) else { return code }
    var result = String.UnicodeScalarView()
    var column = 0
    for scalar in code.unicodeScalars {
      switch scalar {
      case "\n":
        result.append(scalar)
        column = 0
      case "\t":
        let spaces = tabColumns - column % tabColumns
        result.append(contentsOf: repeatElement(" ", count: spaces))
        column += spaces
      default:
        result.append(scalar)
        column += 1
      }
    }
    return DisplayText.code(String(result))
  }

  /// The most nesting indents a block's text: half the column, so text deep in quotes and lists keeps at least half the
  /// column however deep they go. Past it, a nested quote's bar and a nested list's markers stay where the level above
  /// put its own.
  private var maximumIndent: CGFloat { (typography.contentWidth / 2).rounded(.down) }

  /// The left edge of a block that indents its content by `step`, nested at `indent`: `indent`, or less when the
  /// content would pass `maximumIndent`.
  private func nestedEdge(_ indent: CGFloat, step: CGFloat) -> CGFloat {
    max(0, min(indent, maximumIndent - step))
  }

  private mutating func appendQuote(_ blocks: [Block], _ context: Context) {
    flushMarker(context)
    let block = beginDecoratedBlock(padding: 0)
    let edge = nestedEdge(context.indent, step: typography.quoteIndent)
    var inner = context
    inner.indent = edge + typography.quoteIndent
    inner.color = theme.muted
    for child in blocks { appendBlock(child, inner) }
    finishDecoratedBlock(block, style: .quoteBar(theme.border.cgColor), padding: 0, indent: edge)
  }

  private mutating func appendAlert(_ kind: AlertKind, blocks: [Block], lines: LineRange, _ context: Context) {
    flushMarker(context)
    let block = beginDecoratedBlock(padding: typography.alertPaddingY)
    let edge = nestedEdge(context.indent, step: typography.quoteIndent)
    var inner = context
    inner.indent = edge + typography.quoteIndent
    inner.color = theme.foreground
    let titleStyle = TextStyle(size: context.textSize, color: theme.alertTitleColor(for: kind), bold: true)
    let start = output.length
    let spec = beginParagraph(inner)
    append(Self.title(of: kind), titleStyle)
    endParagraph(start: start, spec: spec, newlineStyle: titleStyle, lines: LineRange(start: lines.start, end: lines.start))
    for child in blocks { appendBlock(child, inner) }
    finishDecoratedBlock(
      block, style: .alert(bar: theme.color(for: kind).cgColor, tint: theme.alertTint(for: kind).cgColor),
      padding: typography.alertPaddingY, indent: edge)
  }

  /// Items with their markers in a column left of the text: the column starts `listMarkerInset` in from the margin
  /// for a list in body text, and at its item's text for a nested list. Bullets and task boxes are drawn as
  /// decorations; numbers are text, right-aligned so their dots line up.
  private mutating func appendList(ordered: Bool, start: Int, items: [ListItem], _ context: Context) {
    flushMarker(context)
    let markerStyle = TextStyle(size: context.textSize, color: theme.muted)
    var column = typography.listMarkerColumn
    if ordered {
      let widest = NSAttributedString(string: "\(start + max(0, items.count - 1)).", attributes: attributes(markerStyle))
      column = max(column, (widest.size().width + typography.listMarkerGap).rounded(.up))
    }
    let markerX = nestedEdge(
      context.indent + (context.listDepth == 0 ? typography.listMarkerInset : 0), step: column)
    var inner = context
    inner.indent = markerX + column
    inner.gap = typography.listGap
    inner.listDepth += 1
    // Markers end `listMarkerGap` left of the text; bullets are centred where a task box's centre would be.
    let markerRight = inner.indent - typography.listMarkerGap
    let font = typography.font(size: context.textSize, bold: false, italic: false, monospaced: false)
    let bullet = ListMarker.bullet(depth: inner.listDepth, font: font, theme: theme, typography: typography)
    let boxSize = typography.taskBoxSize.rounded()
    for (index, item) in items.enumerated() {
      if let checked = item.checked {
        let box = ListMarker.taskBox(checked: checked, font: font, theme: theme, typography: typography)
        pendingMarker = .drawn(box, x: markerRight - box.size)
      } else if ordered {
        pendingMarker = .number("\(start + index).", markerStyle, x: markerX, right: markerRight)
      } else {
        pendingMarker = .drawn(bullet, x: markerRight - (boxSize + bullet.size) / 2)
      }
      for child in item.blocks { appendBlock(child, inner) }
      flushMarker(inner)
    }
    setTrailingGap(context.gap)
  }

  /// A grid in a paragraph of its own: the header row bold on `codeBackground`, `border` lines one pixel thick, and
  /// outer corners rounded like the front-matter table's.
  private mutating func appendTable(_ table: TableData, lines: LineRange, _ context: Context) {
    let bodyStyle = TextStyle(size: typography.bodySize, color: context.color)
    let headerStyle = TextStyle(size: typography.bodySize, color: context.color, bold: true)
    let font = typography.font(size: typography.bodySize, bold: false, italic: false, monospaced: false)
    let cell = TableAttachmentCell(
      header: table.header.map { inlineText($0, headerStyle) },
      rows: table.rows.map { row in row.map { inlineText($0, bodyStyle) } },
      alignments: table.alignments, maximumWidth: typography.contentWidth - context.indent,
      style: TableAttachmentCell.Style(
        paddingX: typography.tableCellPaddingX, paddingY: typography.tableCellPaddingY, line: 1,
        border: theme.border.cgColor, headerFill: theme.codeBackground.cgColor,
        cornerRadius: typography.frontMatterCornerRadius,
        minimumTextHeight: (font.ascender - font.descender + font.leading).rounded(.up),
        lineSpacing: typography.tableLineSpacing))
    let start = output.length
    let spec = beginParagraph(context)
    appendAttachment(cell, bodyStyle)
    endParagraph(start: start, spec: spec, newlineStyle: bodyStyle, lines: lines)
  }

  /// A thematic break; `lines` is `nil` for the rule above the footnotes, which has no source.
  private mutating func appendRule(lines: LineRange?, _ context: Context) {
    flushMarker(context)
    let style = TextStyle(size: typography.bodySize, color: context.color)
    let start = output.length
    var spec = beginParagraph(context)
    spec.spaceBefore = typography.ruleSpace
    spec.gap = typography.ruleSpace
    spec.lineSpacing = 0
    spec.fixedLineHeight = typography.ruleThickness
    append("\u{00A0}", style)
    endParagraph(start: start, spec: spec, newlineStyle: style, lines: lines)
    decorate(
      NSRange(location: start, length: output.length - start),
      BlockDecoration(
        style: .rule(theme.border.cgColor), range: NSRange(location: offset + start, length: output.length - start),
        indent: context.indent, topInset: 0, bottomInset: 0))
  }

  /// The footnote's number and a dot in `muted`, right-aligned in a column wide enough for the largest number, then the
  /// definition's blocks right of it at `footnoteScale` of the body size, so every definition's text starts at one x.
  /// The first definition has a rule above it. Definitions come at the end of the page, in the order cmark gives
  /// them, as on GitHub, because the block model already holds them there.
  private mutating func appendFootnoteDefinition(_ label: String, blocks: [Block], lines: LineRange, _ context: Context) {
    flushMarker(context)
    if !hasFootnoteRule {
      hasFootnoteRule = true
      appendRule(lines: nil, context)
    }
    var inner = context
    inner.textSize = context.textSize * typography.footnoteScale
    let numberStyle = TextStyle(size: inner.textSize, color: theme.muted)
    let widest = NSAttributedString(string: "\(max(1, footnoteNumbers.count)).", attributes: attributes(numberStyle))
    inner.indent = context.indent + (widest.size().width + typography.footnoteNumberGap).rounded(.up)
    let number = footnoteNumbers[label].map(String.init) ?? label
    pendingMarker = .number(
      number + ".", numberStyle, x: context.indent, right: inner.indent - typography.footnoteNumberGap)
    if blocks.isEmpty { appendParagraph([], lines: lines, inner) }
    for child in blocks { appendBlock(child, inner) }
    flushMarker(inner)
  }

  /// A bordered two-column table of keys and values.
  private mutating func appendFrontMatter(_ entries: [FrontMatterEntry], lines: LineRange, _ context: Context) {
    flushMarker(context)
    guard !entries.isEmpty else { return }
    let keyStyle = TextStyle(size: typography.codeSize, color: theme.muted, monospaced: true)
    let valueStyle = TextStyle(size: typography.codeSize, color: theme.foreground, monospaced: true)
    let keyWidth = entries.map { NSAttributedString(string: $0.key, attributes: attributes(keyStyle)).size().width }.max() ?? 0
    let paddingX = typography.frontMatterPaddingX, paddingY = typography.frontMatterPaddingY
    let keyColumn = (keyWidth + 2 * paddingX).rounded(.up)
    let block = beginDecoratedBlock(padding: paddingY)
    for entry in entries {
      let start = output.length
      var spec = beginParagraph(context)
      spec.firstLineIndent = context.indent + paddingX
      spec.headIndent = context.indent + keyColumn + paddingX
      spec.tabStop = spec.headIndent
      spec.tailIndent = -paddingX
      spec.gap = 2 * paddingY
      append(DisplayText.prose(entry.key) + "\t", keyStyle)
      append(DisplayText.prose(entry.value), valueStyle)
      endParagraph(start: start, spec: spec, newlineStyle: valueStyle, lines: nil)
    }
    recordSpan(from: block.start, lines: lines)
    setTrailingGap(context.gap)
    finishDecoratedBlock(
      block, style: .frontMatter(border: theme.border.cgColor, keyColumnWidth: keyColumn), padding: paddingY,
      indent: context.indent)
  }

  /// An HTML block of wrappers, headings, rules, comments and the inline tags `InlineHTML` renders shows its content
  /// (`HTMLBlock`): its paragraphs as paragraph text, centred where a wrapper says so. A wrapper a top-level block leaves
  /// open reaches the top-level blocks after it. Any other HTML block shows as its source, and ends that reach, as it may
  /// close the wrapper.
  private mutating func appendHTML(_ html: String, lines: LineRange, _ context: Context) {
    let isTopLevel = isTopLevel(context)
    var frames = isTopLevel ? htmlFrames : []
    guard let parts = HTMLBlock.parts(html, frames: &frames) else {
      if isTopLevel { htmlFrames = [] }
      appendHTMLSource(html, lines: lines, context)
      return
    }
    if isTopLevel { htmlFrames = frames }
    let blockStart = output.length
    for part in parts {
      switch part {
      case .rule:
        appendRule(lines: nil, context)
      case .paragraph(let inlines, let role, let isCentred):
        var style = TextStyle(size: context.textSize, color: context.color)
        let start = output.length
        var spec = beginParagraph(context)
        switch role {
        case .text: break
        case .summary: style.bold = true
        case .heading(let level):
          style = TextStyle(size: typography.headingSize(level: level), color: context.color, bold: true)
          spec.spaceBefore = typography.headingSpaceBefore(level: level)
        }
        spec.isCentred = isCentred
        appendInlines(inlines, style)
        endParagraph(start: start, spec: spec, newlineStyle: style, lines: nil)
      }
    }
    if output.length > blockStart { recordSpan(from: blockStart, lines: lines) }
  }

  /// Raw HTML is shown as its source, monospaced and muted. A line longer than the column wraps: the block does not
  /// scroll sideways as code does, so nothing of it is out of reach.
  private mutating func appendHTMLSource(_ html: String, lines: LineRange, _ context: Context) {
    flushMarker(context)
    let style = TextStyle(size: typography.codeSize, color: theme.muted, monospaced: true)
    let blockStart = output.length
    for line in Self.shownCode(html).split(separator: "\n", omittingEmptySubsequences: false) {
      let start = output.length
      var spec = beginParagraph(context)
      spec.gap = 0
      append(String(line), style)
      endParagraph(start: start, spec: spec, newlineStyle: style, lines: nil)
    }
    recordSpan(from: blockStart, lines: lines)
    setTrailingGap(context.gap)
  }

  // MARK: Inlines

  /// `inlines` in `style`. A `<br>` tag breaks the line, and the source line break right after it adds no space. A tag
  /// that `InlineHTML` pairs with a closing tag later among the same inlines styles the inlines between them; an
  /// `<img>` tag shows its alt text, and a comment nothing, without leaving two spaces where it was. Any other tag is
  /// shown as written.
  private mutating func appendInlines(_ inlines: [Inline], _ style: TextStyle) {
    let tags = inlines.map { inline -> InlineHTML.Tag? in if case .html(let html) = inline { InlineHTML.tag(html) } else { nil } }
    let closes = tags.contains { $0 != nil } ? InlineHTML.closingIndices(tags) : [:]
    var index = inlines.startIndex
    var followsBreakTag = false, followsHidden = false
    while index < inlines.endIndex {
      let inline = inlines[index], tag = tags[index]
      index += 1
      let wasBreakTag = followsBreakTag, wasHidden = followsHidden
      followsBreakTag = false
      followsHidden = false
      switch inline {
      case .text(var text):
        if wasHidden, text.hasPrefix(" "), endsWithSpace { text.removeFirst() }
        append(DisplayText.prose(text), style)
      case .html(let html):
        switch tag {
        case .lineBreak?:
          append("\u{2028}", style)
          followsBreakTag = true
        case .hidden?:
          followsHidden = true
        case .image(let alt)?:
          var muted = style
          muted.color = theme.muted.packed
          append(DisplayText.prose(alt), muted)
        case .open(_, let element)? where htmlDepth < InlineHTML.maxDepth:
          guard let close = closes[index - 1] else {
            append(DisplayText.prose(html), style)
            break
          }
          appendElement(element, Array(inlines[index..<close]), style)
          index = close + 1
        default:
          append(DisplayText.prose(html), style)
        }
      case .code(let code) where isBuildingChip:
        // Code inside a key is part of the key, already in its monospaced style.
        append(DisplayText.prose(code), style)
      case .code(let code):
        if !code.isEmpty {
          appendChip(.code, style) { builder, codeStyle in builder.append(DisplayText.prose(code), codeStyle) }
        }
      case .softBreak:
        if !wasBreakTag && !(wasHidden && endsWithSpace) { append(" ", style) }
      case .lineBreak:
        append("\u{2028}", style)
      case .emphasis(let children):
        var inner = style
        inner.italic = true
        appendInlines(children, inner)
      case .strong(let children):
        var inner = style
        inner.bold = true
        appendInlines(children, inner)
      case .strikethrough(let children):
        var inner = style
        inner.strikethrough = true
        appendInlines(children, inner)
      case .link(let destination, let children):
        appendLink(destination, children, style)
      case .image(_, let alt):
        var inner = style
        inner.color = theme.muted.packed
        append(DisplayText.prose(alt), inner)
      case .footnoteReference(let label):
        var inner = style
        inner.color = theme.accent.packed
        inner.superscript = true
        append(footnoteNumbers[label].map(String.init) ?? DisplayText.prose(label), inner)
      }
    }
  }

  /// Whether the text built so far ends with a space.
  private var endsWithSpace: Bool {
    output.length > 0 && output.mutableString.character(at: output.length - 1) == 0x20
  }

  /// `content`, the inlines between an HTML tag and its closing tag, styled as the tag says.
  private mutating func appendElement(_ element: InlineHTML.Style, _ content: [Inline], _ style: TextStyle) {
    htmlDepth += 1
    defer { htmlDepth -= 1 }
    var inner = style
    switch element {
    case .bold: inner.bold = true
    case .italic: inner.italic = true
    case .strikethrough: inner.strikethrough = true
    case .underline: inner.underline = true
    case .mark: inner.marked = true
    case .small: inner.size = style.size * Self.smallScale
    case .sub:
      inner.isSubscript = true
      inner.superscript = false
    case .sup:
      inner.superscript = true
      inner.isSubscript = false
    case .plain: break
    case .link(let destination?):
      appendLink(destination, content, style)
      return
    case .link(nil): break
    case .code, .key:
      // Inside a chip, a nested key or code tag is part of it.
      guard !isBuildingChip else { break }
      if !content.isEmpty {
        appendChip(element == .key ? .key : .code, style) { builder, chipStyle in builder.appendInlines(content, chipStyle) }
      }
      return
    }
    appendInlines(content, inner)
  }

  /// `<small>` text's size, against the text around it.
  private static let smallScale: CGFloat = 0.85

  /// A link to `destination`, in the accent colour, recorded among the page's links. Inside another link it is part of
  /// that one: links never nest, so they stay in page order.
  private mutating func appendLink(_ destination: String, _ children: [Inline], _ style: TextStyle) {
    var inner = style
    inner.color = theme.accent.packed
    guard !isBuildingLink else {
      appendInlines(children, inner)
      return
    }
    let start = output.length
    isBuildingLink = true
    appendInlines(children, inner)
    isBuildingLink = false
    links.append(PageLink(characters: NSRange(location: offset + start, length: output.length - start), destination: destination))
  }

  /// Inline code or a key: what `content` appends, given the chip's monospaced style, on a chip of its own.
  ///
  /// The chip reaches its padding past the text on both sides, and the text around it is kerned apart by as much: the
  /// character before the chip, and the chip's last character. At the start of a paragraph or line, or right after
  /// another chip, a word joiner (zero width, no break) is put before the chip to carry that kerning; after another
  /// chip it carries `chipGap` more, so neighbouring keys stay apart. Every chip has its own `InlineCodeChip`, so
  /// neighbouring chips are separate runs and draw separately.
  private mutating func appendChip(
    _ chip: Chip, _ style: TextStyle, _ content: (inout AttributedBuilder, TextStyle) -> Void
  ) {
    var chipStyle = style
    chipStyle.size = style.size * typography.codeSize / typography.bodySize
    chipStyle.monospaced = true
    let padding = typography.inlineCodePaddingX
    let written = output.mutableString
    let followsChip =
      written.length > 0 && output.attribute(.inlineCodeChip, at: written.length - 1, effectiveRange: nil) != nil
    if written.length == 0 || followsChip || [0x0A, 0x09, 0x2028].contains(written.character(at: written.length - 1)) {
      append("\u{2060}", style)
    }
    let carrier = NSRange(location: output.length - 1, length: 1)
    output.addAttribute(.kern, value: padding + (followsChip ? typography.chipGap : 0), range: carrier)
    let start = output.length
    let wasBuildingChip = isBuildingChip
    isBuildingChip = true
    content(&self, chipStyle)
    isBuildingChip = wasBuildingChip
    guard output.length > start else { return }
    output.addAttribute(.kern, value: padding, range: NSRange(location: output.length - 1, length: 1))
    let value = InlineCodeChip(
      fill: theme.chipBackground.cgColor, border: chip == .key ? theme.border.cgColor : nil, line: typography.hairline,
      cornerRadius: typography.inlineCodeCornerRadius, insetY: typography.inlineCodeInsetY,
      paddingX: typography.inlineCodePaddingX)
    output.addAttribute(.inlineCodeChip, value: value, range: NSRange(location: start, length: output.length - start))
  }

  private mutating func append(_ text: String, _ style: TextStyle) {
    output.append(NSAttributedString(string: text, attributes: attributes(style)))
  }

  /// One attachment character drawn by `cell`, in `style`'s font, recorded with its height for the page's estimates.
  private mutating func appendAttachment(_ cell: NSTextAttachmentCell, _ style: TextStyle) {
    attachments.append(
      PageAttachment(
        character: offset + output.length, height: cell.cellSize().height, image: cell as? ImageAttachmentCell))
    let attachment = NSTextAttachment()
    attachment.attachmentCell = cell
    let text = NSMutableAttributedString(attachment: attachment)
    text.addAttributes(attributes(style), range: NSRange(location: 0, length: text.length))
    output.append(text)
  }

  /// `inlines` styled on their own, as for a table cell. Links in them are not recorded as page links.
  private mutating func inlineText(_ inlines: [Inline], _ style: TextStyle) -> NSAttributedString {
    let pageOutput = output, pageLinks = links
    output = NSMutableAttributedString()
    appendInlines(inlines, style)
    let text = output
    output = pageOutput
    links = pageLinks
    return text
  }

  /// Calls `body` with the characters and colour of each of `tokens`, for code that starts at character `codeStart`
  /// and is `codeLength` UTF-16 code units long. Tokens reaching outside the code are skipped.
  static func forEachHighlight(
    _ tokens: some Sequence<HighlightToken>, codeStart: Int, codeLength: Int, theme: Theme,
    _ body: (NSRange, NSColor) -> Void
  ) {
    var colors: [String: NSColor] = [:]
    for token in tokens where token.range.lowerBound >= 0 && token.range.upperBound <= codeLength {
      let color = colors[token.scope] ?? theme.color(forScope: token.scope).nsColor
      colors[token.scope] = color
      body(NSRange(location: codeStart + token.range.lowerBound, length: token.range.count), color)
    }
  }

  // MARK: Paragraphs

  /// Starts a paragraph at `context`'s indent: takes the pending padding and writes the pending marker.
  private mutating func beginParagraph(_ context: Context) -> ParagraphSpec {
    var spec = ParagraphSpec(
      firstLineIndent: context.indent, headIndent: context.indent, padBefore: pendingPadBefore, gap: context.gap,
      lineSpacing: typography.lineSpacing)
    pendingPadBefore = 0
    switch pendingMarker {
    case nil:
      break
    case .number(let text, let style, let x, let right):
      // A right-aligned tab ends the number at `right`; a left-aligned one starts the text at the item's indent.
      spec.firstLineIndent = x
      spec.rightTabStop = right
      spec.tabStop = context.indent
      append("\t" + text + "\t", style)
    case .drawn(let marker, let x):
      markerToDecorate = (marker, x, output.length)
    }
    pendingMarker = nil
    return spec
  }

  /// Ends the paragraph that began at `start`. `lines` records it as a block for line mapping.
  private mutating func endParagraph(start: Int, spec: ParagraphSpec, newlineStyle: TextStyle, lines: LineRange?) {
    var spec = spec
    // Only a paragraph of plain text: tab stops (a number's column, a front matter row) and code are not mirrored.
    if spec.tabStop == nil && spec.rightTabStop == nil && !spec.clips && !spec.isCentred {
      spec.isRightToLeft = Self.startsRightToLeft(
        output.mutableString, NSRange(location: start, length: output.length - start))
    }
    append("\n", newlineStyle)
    if offset == 0 && start == 0 { leadingPad = spec.padBefore }
    let range = NSRange(location: start, length: output.length - start)
    output.addAttribute(.paragraphStyle, value: paragraphStyle(spec), range: range)
    paragraphs.append((range, spec))
    if let lines { spans.append(BlockSpan(characters: NSRange(location: offset + start, length: range.length), lines: lines)) }
    if let (marker, x, character) = markerToDecorate {
      markerToDecorate = nil
      let local = NSRange(location: character, length: 1)
      decorate(
        local,
        BlockDecoration(
          style: .listMarker(marker), range: NSRange(location: offset + character, length: 1), indent: x, topInset: 0,
          bottomInset: 0))
    }
  }

  /// Whether the first letter in `range` of `text` is in a right-to-left script (Hebrew, Arabic, Syriac, Thaana, N'Ko and
  /// the like), as the Unicode bidi algorithm finds a paragraph's direction and GitHub's `dir="auto"` follows it. Looks
  /// at the first 512 UTF-16 units only.
  static func startsRightToLeft(_ text: NSString, _ range: NSRange) -> Bool {
    var index = range.location
    let end = min(range.upperBound, range.location + 512)
    while index < end {
      var value = UInt32(text.character(at: index))
      index += 1
      if (0xD800..<0xDC00).contains(value), index < end {
        let low = UInt32(text.character(at: index))
        guard (0xDC00..<0xE000).contains(low) else { continue }
        value = 0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00)
        index += 1
      }
      guard let scalar = Unicode.Scalar(value), scalar.properties.isAlphabetic else { continue }
      switch value {
      case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: return true
      default: return false
      }
    }
    return false
  }

  /// Writes a marker still waiting for a paragraph on a line of its own, as when a list item starts with a code block.
  private mutating func flushMarker(_ context: Context) {
    guard pendingMarker != nil else { return }
    let style = TextStyle(size: context.textSize, color: context.color)
    let start = output.length
    let spec = beginParagraph(context)
    endParagraph(start: start, spec: spec, newlineStyle: style, lines: nil)
  }

  private mutating func recordSpan(from start: Int, lines: LineRange) {
    spans.append(BlockSpan(characters: NSRange(location: offset + start, length: output.length - start), lines: lines))
  }

  /// Sets the space after the last paragraph, which is the space after the block that just ended.
  private mutating func setTrailingGap(_ gap: CGFloat) {
    guard var last = paragraphs.last else { return }
    last.spec.gap = gap
    restyleLastParagraph(last.spec)
  }

  private mutating func restyleLastParagraph(_ spec: ParagraphSpec) {
    guard let index = paragraphs.indices.last else { return }
    paragraphs[index].spec = spec
    output.addAttribute(.paragraphStyle, value: paragraphStyle(spec), range: paragraphs[index].range)
  }

  // MARK: Decorations

  private struct DecoratedBlock {
    var start: Int
    var firstParagraph: Int
    /// Padding pending from enclosing blocks when this block started.
    var outerPadBefore: CGFloat
  }

  /// Starts a block drawn with a decoration that reaches `padding` above its first line.
  private mutating func beginDecoratedBlock(padding: CGFloat) -> DecoratedBlock {
    defer { pendingPadBefore += padding }
    return DecoratedBlock(start: output.length, firstParagraph: paragraphs.count, outerPadBefore: pendingPadBefore)
  }

  /// Ends a decorated block: pads its last paragraph by `padding` and records the decoration over its characters.
  /// Returns the decoration, or nil when the block has no paragraph.
  @discardableResult private mutating func finishDecoratedBlock(
    _ block: DecoratedBlock, style: BlockDecoration.Style, padding: CGFloat, indent: CGFloat
  ) -> BlockDecoration? {
    guard paragraphs.count > block.firstParagraph, var last = paragraphs.last else {
      pendingPadBefore = block.outerPadBefore
      return nil
    }
    last.spec.padAfter += padding
    restyleLastParagraph(last.spec)
    let first = paragraphs[block.firstParagraph].spec
    let local = NSRange(location: block.start, length: output.length - block.start)
    let decoration = BlockDecoration(
      style: style, range: NSRange(location: offset + local.location, length: local.length), indent: indent,
      topInset: first.padBefore - block.outerPadBefore, bottomInset: last.spec.padAfter - last.spec.lineSpacing)
    decorate(local, decoration)
    return decoration
  }

  /// Adds `decoration` outside any decorations already over `range`.
  private mutating func decorate(_ range: NSRange, _ decoration: BlockDecoration) {
    var runs: [(NSRange, [BlockDecoration])] = []
    output.enumerateAttribute(.blockDecorations, in: range) { value, run, _ in
      runs.append((run, (value as? BlockDecorations)?.decorations ?? []))
    }
    for (run, inner) in runs {
      output.addAttribute(.blockDecorations, value: BlockDecorations([decoration] + inner), range: run)
    }
  }

  // MARK: Attributes

  private mutating func attributes(_ style: TextStyle) -> [NSAttributedString.Key: Any] {
    if let cached = attributesCache[style] { return cached }
    let size = style.superscript || style.isSubscript ? style.size * 0.75 : style.size
    var attributes: [NSAttributedString.Key: Any] = [
      .font: typography.font(size: size, bold: style.bold, italic: style.italic, monospaced: style.monospaced),
      .foregroundColor: RGB(packed: style.color).nsColor,
    ]
    if style.strikethrough { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    if style.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
    if style.marked { attributes[.backgroundColor] = theme.markBackground.nsColor }
    if style.superscript { attributes[.baselineOffset] = style.size * 0.35 }
    if style.isSubscript { attributes[.baselineOffset] = -style.size * 0.2 }
    attributesCache[style] = attributes
    return attributes
  }

  private mutating func paragraphStyle(_ spec: ParagraphSpec) -> NSParagraphStyle {
    if let cached = paragraphStyleCache[spec] { return cached }
    let style = NSMutableParagraphStyle()
    if spec.isRightToLeft {
      // Indents count from the leading edge, the right one in right-to-left text; mirrored, the text keeps to the same
      // part of the column, clear of list markers and quote bars on its left.
      style.baseWritingDirection = .rightToLeft
      style.firstLineHeadIndent = -spec.tailIndent
      style.headIndent = -spec.tailIndent
      style.tailIndent = -spec.headIndent
    } else {
      // Left to right even for text that starts in another script, where indents and tab stops are not mirrored: a
      // numbered item, a code line or a front matter row.
      style.baseWritingDirection = .leftToRight
      style.firstLineHeadIndent = spec.firstLineIndent
      style.headIndent = spec.headIndent
      style.tailIndent = spec.tailIndent
    }
    style.lineSpacing = spec.lineSpacing
    style.paragraphSpacingBefore = spec.spaceBefore + spec.padBefore
    // The used rect of the last line already holds its line spacing, and a decorated block's edge is drawn `padAfter`
    // below its text, without that line spacing. Spacing after the edge is then the line spacing plus the gap, as
    // below a paragraph's last line.
    style.paragraphSpacing = spec.padAfter + spec.gap
    style.tabStops =
      (spec.rightTabStop.map { [NSTextTab(textAlignment: .right, location: $0)] } ?? [])
      + (spec.tabStop.map { [NSTextTab(textAlignment: .left, location: $0)] } ?? [])
    style.lineBreakMode = spec.clips ? .byClipping : .byWordWrapping
    if spec.isCentred { style.alignment = .center }
    if spec.isRightToLeft { style.alignment = .right }
    if let height = spec.fixedLineHeight {
      style.minimumLineHeight = height
      style.maximumLineHeight = height
    }
    paragraphStyleCache[spec] = style
    return style
  }

  private static func title(of kind: AlertKind) -> String {
    switch kind {
    case .note: "Note"
    case .tip: "Tip"
    case .important: "Important"
    case .warning: "Warning"
    case .caution: "Caution"
    }
  }
}

// MARK: - Building blocks

/// Where a block is being built: its left edge, text colour and size, the space after it, and how many lists hold it.
private struct Context {
  var indent: CGFloat
  var color: RGB
  var gap: CGFloat
  var listDepth: Int
  /// The size of paragraph text.
  var textSize: CGFloat
}

/// Text on a chip.
private enum Chip: Hashable {
  /// Inline code, on `chipBackground`.
  case code
  /// A `<kbd>` key, on `chipBackground` with a `border` outline.
  case key
}

/// A list item's marker, or a footnote's number, put at the start of the item's first paragraph.
private enum Marker {
  /// Text in a column left of the paragraph's text, from `x`, right-aligned at `right`.
  case number(String, TextStyle, x: CGFloat, right: CGFloat)
  /// A bullet or task box drawn with its left edge at `x`, beside the paragraph's first line.
  case drawn(ListMarker, x: CGFloat)
}

/// The character attributes of a run of text.
private struct TextStyle: Hashable {
  var size: CGFloat
  /// `RGB` packed by `RGB.packed`, so the style can be a dictionary key.
  var color: UInt32
  var bold = false
  var italic = false
  var monospaced = false
  var strikethrough = false
  var underline = false
  /// On the `<mark>` fill.
  var marked = false
  var superscript = false
  var isSubscript = false

  init(size: CGFloat, color: RGB, bold: Bool = false, monospaced: Bool = false) {
    self.size = size
    self.color = color.packed
    self.bold = bold
    self.monospaced = monospaced
  }
}

/// The paragraph attributes of one paragraph. Spacing is split into what lies inside decorated blocks
/// (`padBefore`, `padAfter`) and what lies between blocks (`spaceBefore`, `gap`).
private struct ParagraphSpec: Hashable {
  var firstLineIndent: CGFloat
  var headIndent: CGFloat
  /// Negative: measured from the container's right edge.
  var tailIndent: CGFloat = 0
  var spaceBefore: CGFloat = 0
  var padBefore: CGFloat
  var padAfter: CGFloat = 0
  var gap: CGFloat
  var lineSpacing: CGFloat
  /// A left-aligned tab stop.
  var tabStop: CGFloat?
  /// A right-aligned tab stop, left of `tabStop`.
  var rightTabStop: CGFloat?
  var fixedLineHeight: CGFloat?
  var clips = false
  var isCentred = false
  /// Set right to left and right-aligned, its indents mirrored, for a paragraph whose first letter is in a
  /// right-to-left script (`endParagraph`).
  var isRightToLeft = false
}

/// A rendered diagram's bitmap, which is immutable, handed to the image decode queue.
private struct SendableImage: @unchecked Sendable {
  let image: CGImage

  init(_ image: CGImage) { self.image = image }
}

extension RGB {
  var packed: UInt32 { UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b) }

  init(packed: UInt32) {
    self.init(r: UInt8(packed >> 16 & 0xFF), g: UInt8(packed >> 8 & 0xFF), b: UInt8(packed & 0xFF))
  }
}
