import AppKit
import RexmdDocument

/// A table in the page: one attachment cell that measures and draws the whole grid, sized when its text is built.
///
/// Each column is as wide as its widest cell on one line. When the columns are wider than the space for the
/// table, every column no wider than an equal share of that space keeps its width, the others shrink in
/// proportion to their widths, and their text wraps. The outer corners are rounded. Drawn for a y-down graphics
/// context, as `Page.draw` sets up.
final class TableAttachmentCell: NSTextAttachmentCell {
  struct Style {
    var paddingX: CGFloat
    var paddingY: CGFloat
    /// The thickness of the grid lines.
    var line: CGFloat
    var border: CGColor
    var headerFill: CGColor
    /// The radius of the table's outer corners.
    var cornerRadius: CGFloat
    /// The text height of a cell, at least: one line of body text, so empty cells keep their row's height.
    var minimumTextHeight: CGFloat
    /// Space between the lines of a wrapped cell, so chips on neighbouring lines stay apart. Text measures leave it
    /// out after the last line, so a one-line cell is as tall without it.
    var lineSpacing: CGFloat = 0
  }

  private static let measuring: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

  /// Row 0 is the header. Every row has one cell per column.
  let cells: [[NSAttributedString]]
  /// Cells holding inline code, as `row * columns + column`. Only a `PageLayoutManager` draws inline code's chips, so
  /// these cells are drawn through text systems of their own, made when each is first drawn.
  private let cellsWithChips: Set<Int>
  private var chipTextStorages: [Int: NSTextStorage] = [:]
  private let style: Style
  /// The space left and right of each cell's text: `style.paddingX`, or less when the columns are many.
  private let paddingX: CGFloat
  /// Each column's text width, without padding.
  private let textWidths: [CGFloat]
  /// Each row's height, with padding and without grid lines.
  let rowHeights: [CGFloat]
  private let size: CGSize

  /// `header` has one cell per column; a row with fewer cells is filled with empty ones and extra cells are
  /// dropped. The table is at most `maximumWidth` wide, grid lines included, unless its grid lines alone are wider.
  ///
  /// Each cell is measured once, on one line. Only cells wider than their column after fitting are measured
  /// again, wrapped to the column.
  init(
    header: [NSAttributedString], rows: [[NSAttributedString]], alignments: [TableAlignment], maximumWidth: CGFloat,
    style: Style
  ) {
    let columns = header.count
    let grid = ([header] + rows).map { row in
      (0..<columns).map { $0 < row.count ? row[$0] : NSAttributedString() }
    }
    // Measured left-aligned, as alignment needs a bounded width to place text, but with the line spacing, so a cell
    // broken by `<br>` is as tall as its lines drawn.
    let oneLine = grid.map { row in
      row.map { Self.measure(Self.aligned($0, .left, lineSpacing: style.lineSpacing), width: .greatestFiniteMagnitude) }
    }
    cells = grid.map { row in
      row.enumerated().map { column, text in
        Self.aligned(text, column < alignments.count ? alignments[column] : .left, lineSpacing: style.lineSpacing)
      }
    }
    var withChips = Set<Int>()
    for (row, texts) in grid.enumerated() {
      for (column, text) in texts.enumerated() where Self.hasChip(text) { withChips.insert(row * columns + column) }
    }
    cellsWithChips = withChips
    let natural = (0..<columns).map { column in oneLine.map { $0[column].width }.max() ?? 0 }
    // With many columns the padding gives way first: at most a quarter of each column's equal share of the room,
    // and not under 2 px a side unless the room is too small even for that.
    let room = max(0, maximumWidth - CGFloat(columns + 1) * style.line)
    let share = columns > 0 ? room / CGFloat(columns) : 0
    paddingX = min(style.paddingX, max(2, (share / 4).rounded(.down)), (share / 2).rounded(.down))
    let available = room - CGFloat(columns) * 2 * paddingX
    var minimum = [CGFloat](repeating: 0, count: columns)
    if natural.reduce(0, +) > available {
      // Only a cell wider than the column's longest word so far can hold a longer one.
      for (row, sizes) in zip(grid, oneLine) {
        for column in 0..<columns where sizes[column].width > minimum[column] {
          minimum[column] = max(minimum[column], Self.longestWordWidth(row[column]))
        }
      }
    }
    let widths = Self.fit(natural, minimum: minimum, into: available)
    rowHeights = zip(cells, oneLine).map { row, sizes in
      var text: CGFloat = 0
      for column in 0..<columns {
        let fits = sizes[column].width <= widths[column]
        text = max(text, fits ? sizes[column].height : Self.measure(row[column], width: max(1, widths[column])).height)
      }
      return max(text, style.minimumTextHeight).rounded(.up) + 2 * style.paddingY
    }
    textWidths = widths
    self.style = style
    size = CGSize(
      width: widths.reduce(0, +) + CGFloat(columns) * 2 * paddingX + CGFloat(columns + 1) * style.line,
      height: rowHeights.reduce(0, +) + CGFloat(rowHeights.count + 1) * style.line)
    super.init()
  }

  required init(coder: NSCoder) {
    fatalError("TableAttachmentCell is not archived")
  }

  override func cellSize() -> NSSize { size }

  override func cellBaselineOffset() -> NSPoint { .zero }

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
    guard let context = NSGraphicsContext.current?.cgContext, !textWidths.isEmpty else { return }
    let frame = CGRect(origin: CGPoint(x: cellFrame.minX.rounded(), y: cellFrame.minY.rounded()), size: size)
    let line = style.line
    var lefts: [CGFloat] = [], x = frame.minX + line
    for width in textWidths {
      lefts.append(x)
      x += width + 2 * paddingX + line
    }
    var tops: [CGFloat] = [], y = frame.minY + line
    for height in rowHeights {
      tops.append(y)
      y += height + line
    }

    // The header fill and the inner lines inside the rounded outline, then the outline, drawn as the front-matter
    // table's is.
    let radius = min(style.cornerRadius, frame.width / 2, frame.height / 2)
    context.saveGState()
    context.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.clip()
    context.setFillColor(style.headerFill)
    context.fill(CGRect(x: frame.minX, y: tops[0], width: frame.width, height: rowHeights[0]))
    context.setFillColor(style.border)
    for left in lefts.dropFirst() {
      context.fill(CGRect(x: left - line, y: frame.minY, width: line, height: frame.height))
    }
    for top in tops.dropFirst() { context.fill(CGRect(x: frame.minX, y: top - line, width: frame.width, height: line)) }
    context.restoreGState()
    strokeRoundedOutline(of: frame, radius: radius, line: line, color: style.border, in: context)

    // Only the rows in the clip, so a long table drawn a tile at a time costs about one tile of text each time.
    // Text in a column too narrow for one character still stays inside the table.
    let visible = context.boundingBoxOfClipPath
    context.saveGState()
    defer { context.restoreGState() }
    context.clip(to: frame)
    for (row, top) in tops.enumerated() where top < visible.maxY && top + rowHeights[row] > visible.minY {
      for (column, text) in cells[row].enumerated() {
        let rect = CGRect(
          x: lefts[column] + paddingX, y: top + style.paddingY, width: max(1, textWidths[column]),
          height: rowHeights[row] - 2 * style.paddingY)
        if let storage = chipTextStorage(row: row, column: column, width: rect.width),
          let layoutManager = storage.layoutManagers.first, let container = layoutManager.textContainers.first
        {
          let glyphs = layoutManager.glyphRange(for: container)
          layoutManager.drawBackground(forGlyphRange: glyphs, at: rect.origin)
          layoutManager.drawGlyphs(forGlyphRange: glyphs, at: rect.origin)
        } else {
          text.draw(with: rect, options: Self.measuring, context: nil)
        }
      }
    }
  }

  /// The text system that draws the cell at `row` and `column`, `width` wide, when the cell holds inline code;
  /// otherwise `nil`, and the cell's text is drawn directly.
  private func chipTextStorage(row: Int, column: Int, width: CGFloat) -> NSTextStorage? {
    let key = row * textWidths.count + column
    guard cellsWithChips.contains(key) else { return nil }
    if let storage = chipTextStorages[key] { return storage }
    let storage = Self.textSystem(cells[row][column], width: width)
    chipTextStorages[key] = storage
    return storage
  }

  /// A text storage holding `text`, laid out by a `PageLayoutManager` in a container `width` wide.
  private static func textSystem(_ text: NSAttributedString, width: CGFloat) -> NSTextStorage {
    let storage = NSTextStorage(attributedString: text)
    let layoutManager = PageLayoutManager()
    let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
    return storage
  }

  /// Whether `text` holds inline code or a key.
  private static func hasChip(_ text: NSAttributedString) -> Bool {
    var found = false
    text.enumerateAttribute(.inlineCodeChip, in: NSRange(location: 0, length: text.length)) { value, _, stop in
      guard value != nil else { return }
      found = true
      stop.pointee = true
    }
    return found
  }

  /// Column text widths that fit `available`: unchanged when they already fit; otherwise columns no wider than an
  /// equal share of the width left keep their width, and the rest share what remains in proportion to their widths.
  /// The result never adds up to more than `available`.
  static func fit(_ natural: [CGFloat], into available: CGFloat) -> [CGFloat] {
    let available = max(0, available)
    guard natural.reduce(0, +) > available else { return natural }
    var flexible = Array(natural.indices), remaining = available
    while true {
      let share = remaining / CGFloat(flexible.count)
      let keeping = flexible.filter { natural[$0] <= share }
      // The flexible columns are always wider in total than `remaining`, so at least one stays flexible.
      guard !keeping.isEmpty else { break }
      remaining -= keeping.reduce(0) { $0 + natural[$1] }
      flexible.removeAll { keeping.contains($0) }
    }
    let total = flexible.reduce(0) { $0 + natural[$1] }
    var widths = natural
    for column in flexible { widths[column] = (natural[column] * remaining / total).rounded(.down) }
    return widths
  }

  /// Column text widths that fit `available`, much as a browser fits an automatic table: no column narrower than its
  /// longest word (`minimum`) or its natural width, whichever is less, so a short word is not broken while another
  /// column has room to give; the width left over is shared as `fit(_:into:)` shares it. The longest words take at most
  /// half of `available`: past that, the widest of them are lowered to one level and only those break, so a column of
  /// long text keeps room to read.
  static func fit(_ natural: [CGFloat], minimum: [CGFloat], into available: CGFloat) -> [CGFloat] {
    let available = max(0, available)
    guard natural.reduce(0, +) > available else { return natural }
    var floor = natural.indices.map { min(natural[$0], $0 < minimum.count ? minimum[$0] : 0) }
    if floor.reduce(0, +) > available / 2 {
      let level = Self.level(floor, fitting: available / 2)
      floor = floor.map { min($0, level).rounded(.down) }
    }
    let rest = fit(natural.indices.map { natural[$0] - floor[$0] }, into: available - floor.reduce(0, +))
    return natural.indices.map { floor[$0] + rest[$0] }
  }

  /// The level at which `values`, each lowered to at most it, add up to `total`.
  private static func level(_ values: [CGFloat], fitting total: CGFloat) -> CGFloat {
    var remaining = total, count = values.count
    for value in values.sorted() {
      guard value * CGFloat(count) > remaining else {
        remaining -= value
        count -= 1
        continue
      }
      return remaining / CGFloat(count)
    }
    return values.max() ?? 0
  }

  /// The width of the longest run of `text` between spaces, rounded up to whole pixels: the narrowest the cell can be
  /// without breaking a word. The run with the most characters is measured.
  private static func longestWordWidth(_ text: NSAttributedString) -> CGFloat {
    let string = text.string as NSString
    var longest = NSRange(location: 0, length: 0), start = 0
    for index in 0...string.length {
      let isEnd = index == string.length
      if isEnd || [0x20, 0x09, 0x0A, 0x2028].contains(string.character(at: index)) {
        if index - start > longest.length { longest = NSRange(location: start, length: index - start) }
        start = index + 1
      }
    }
    guard longest.length > 0 else { return 0 }
    return text.attributedSubstring(from: longest).size().width.rounded(.up)
  }

  /// The size of `text` wrapped to `width`, rounded up to whole pixels. Text with chips is measured by the text system
  /// that draws it, so it wraps where it was measured to.
  private static func measure(_ text: NSAttributedString, width: CGFloat) -> CGSize {
    guard text.length > 0 else { return .zero }
    let bounds: CGRect
    if hasChip(text) {
      let storage = textSystem(text, width: width)
      guard let layoutManager = storage.layoutManagers.first, let container = layoutManager.textContainers.first
      else { return .zero }
      layoutManager.ensureLayout(for: container)
      bounds = layoutManager.usedRect(for: container)
    } else {
      bounds = text.boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude), options: measuring, context: nil)
    }
    return CGSize(width: bounds.width.rounded(.up), height: bounds.height.rounded(.up))
  }

  /// `text`, wrapping by word, `lineSpacing` apart, and aligned as its column is.
  private static func aligned(
    _ text: NSAttributedString, _ alignment: TableAlignment, lineSpacing: CGFloat
  ) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.lineSpacing = lineSpacing
    switch alignment {
    case .left: paragraph.alignment = .left
    case .center: paragraph.alignment = .center
    case .right: paragraph.alignment = .right
    }
    let result = NSMutableAttributedString(attributedString: text)
    result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
    return result
  }
}
