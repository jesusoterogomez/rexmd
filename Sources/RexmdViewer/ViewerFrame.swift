import RexmdScroll
import RexmdTerminal

/// Where the viewer's parts go in a pane: the bar across the top, `barHeightPx` tall (from
/// `ChromeLayout.barHeightPx`, so it can end part-way down a row), and the page from right under it to the last row.
public struct ViewerGeometry: Equatable, Sendable {
  public let pane: PaneSize
  public let barHeightPx: Int

  /// The geometry of `pane` at display scale `scale`.
  public init(pane: PaneSize, scale: Double) {
    self.pane = pane
    barHeightPx = ChromeLayout.barHeightPx(cellHeightPx: pane.cellHeightPx, scale: scale)
  }

  public var cellWidthPx: Int { pane.cellWidthPx }
  public var cellHeightPx: Int { pane.cellHeightPx }
  /// The page's top, in pane pixels: the bar's bottom.
  public var viewTopPx: Int { barHeightPx }
  /// The terminal row (1-based) holding the page's top, and how far down that row the page starts.
  public var pageTop: (row: Int, offsetPx: Int) {
    let (row, offset) = cellPosition(ofPx: viewTopPx, cellPx: cellHeightPx)
    return (row, offset)
  }
  /// The first terminal row wholly below the bar, for cell text in the page area.
  public var firstPageRow: Int { cellHeightPx > 0 ? (viewTopPx + cellHeightPx - 1) / cellHeightPx + 1 : 2 }
  /// The page area's height: from the bar's bottom to the last row's.
  public var viewHeightPx: Int { max(0, pane.rows * cellHeightPx - viewTopPx) }
  /// Fewer than 4 rows, narrower than 120 px, or less than two rows of page under the bar: the viewer shows a one-line
  /// message instead of the page.
  public var isTooSmall: Bool { pane.rows < 4 || pane.widthPx < 120 || viewHeightPx < 2 * cellHeightPx }
}

/// Everything one frame places, by image id. `tileImage` gives the image id of a slice's tile.
public struct FrameInput {
  public var slices: [Slice]
  public var tileImage: (Int) -> UInt32
  /// The tile images placed by the previous frame; those not placed again lose their placement.
  public var previouslyPlaced: Set<UInt32>
  public var bar: UInt32
  public var progress: UInt32
  /// How much of the progress strip shows, from the left; 0 or less shows none.
  public var progressWidthPx: Int
  public var paneWidthPx: Int
  /// The scrollbar thumb's image, nil for no thumb, and where its top-left corner goes: the terminal row (1-based),
  /// pixels down inside that row, and pixels from the pane's left edge.
  public var thumb: UInt32?
  public var thumbRow: Int
  public var thumbOffsetY: Int
  public var thumbX: Int
  /// The pane's last row.
  public var lastRow: Int
  public var cellWidthPx: Int
  public var cellHeightPx: Int
  /// The bar's height (`ViewerGeometry.barHeightPx`); it may reach into the second row.
  public var barHeightPx: Int
  /// The progress strip's height: it covers the bar's bottom rows.
  public var progressHeightPx: Int
  public var thumbWidthPx: Int
  public var thumbLengthPx: Int
  /// Commands written first inside the update, such as transmissions of the tiles placed and deletes of the images
  /// they replace, so the terminal shows the change in one step.
  public var commands: String
  /// The pane columns the tiles cover: from `tileX` pixels, `tileWidthPx` of them (nil: the pane's width). Tiles of a
  /// pane much wider than the page's content column cover only the columns anything is drawn in (`Page.drawnColumns`).
  public var tileX: Int
  public var tileWidthPx: Int?
  /// The page area's height; the backdrop fills the margins beside the tiles from its top down that far.
  public var pageAreaHeightPx: Int
  /// The strip of the page's background colour shown where overscroll pulls the page's top down (`TileRasterizer
  /// .fillBackground`), instead of the terminal's own background: its image, the terminal row and pixels down inside it
  /// where the page area's top is, and how tall the strip shows. No image or a height of 0 or less shows none.
  public var backdrop: UInt32?
  public var backdropRow: Int
  public var backdropOffsetY: Int
  public var backdropHeightPx: Int
  /// The same image placed again (placement 2) under the end of a page shorter than the page area, from where the
  /// page ends down to the pane's bottom: the terminal row and pixels down inside it where it starts, and how tall.
  /// A height of 0 or less shows none.
  public var backdropBottomRow: Int
  public var backdropBottomOffsetY: Int
  public var backdropBottomHeightPx: Int
  /// The link footer: its image (nil for none), its size, and where its top-left corner goes in the pane.
  public var footer: UInt32?
  public var footerWidthPx: Int
  public var footerHeightPx: Int
  public var footerX: Int
  public var footerY: Int
  /// The find panel while find is open: its image (nil for none), its size, and where its top-left corner goes in the pane.
  public var findPanel: UInt32?
  public var findPanelWidthPx: Int
  public var findPanelHeightPx: Int
  public var findPanelX: Int
  public var findPanelY: Int
  /// The code block copy button while a block is hovered: its image (nil for none), its size, and where its top-left corner
  /// goes in the pane.
  public var codeCopy: UInt32?
  public var codeCopyWidthPx: Int
  public var codeCopyHeightPx: Int
  public var codeCopyX: Int
  public var codeCopyY: Int
  /// While the diagram viewer is open: the part of its picture that shows, its zoom pill and its close button.
  public var diagram: FrameImage?
  public var diagramControls: FrameImage?
  public var diagramClose: FrameImage?
  /// A wide code block or diagram sliding sideways: the part of its picture where it moves, and its sideways indicator.
  public var blockSlide: FrameImage?
  public var blockSlideThumb: FrameImage?

  public init(
    slices: [Slice], tileImage: @escaping (Int) -> UInt32, previouslyPlaced: Set<UInt32>, bar: UInt32, progress: UInt32,
    progressWidthPx: Int, paneWidthPx: Int, thumb: UInt32?, thumbRow: Int, thumbOffsetY: Int, thumbX: Int, lastRow: Int,
    cellWidthPx: Int = 0, cellHeightPx: Int = 0, barHeightPx: Int, progressHeightPx: Int = 0, thumbWidthPx: Int = 0,
    thumbLengthPx: Int = 0, commands: String = "", tileX: Int = 0, tileWidthPx: Int? = nil, pageAreaHeightPx: Int = 0,
    backdrop: UInt32? = nil, backdropRow: Int = 1,
    backdropOffsetY: Int = 0, backdropHeightPx: Int = 0, backdropBottomRow: Int = 1, backdropBottomOffsetY: Int = 0,
    backdropBottomHeightPx: Int = 0, footer: UInt32? = nil, footerWidthPx: Int = 0, footerHeightPx: Int = 0,
    footerX: Int = 0, footerY: Int = 0, findPanel: UInt32? = nil, findPanelWidthPx: Int = 0, findPanelHeightPx: Int = 0,
    findPanelX: Int = 0, findPanelY: Int = 0, codeCopy: UInt32? = nil, codeCopyWidthPx: Int = 0, codeCopyHeightPx: Int = 0,
    codeCopyX: Int = 0, codeCopyY: Int = 0, diagram: FrameImage? = nil, diagramControls: FrameImage? = nil,
    diagramClose: FrameImage? = nil, blockSlide: FrameImage? = nil, blockSlideThumb: FrameImage? = nil
  ) {
    self.blockSlide = blockSlide
    self.blockSlideThumb = blockSlideThumb
    self.diagram = diagram
    self.diagramControls = diagramControls
    self.diagramClose = diagramClose
    self.codeCopy = codeCopy
    self.codeCopyWidthPx = codeCopyWidthPx
    self.codeCopyHeightPx = codeCopyHeightPx
    self.codeCopyX = codeCopyX
    self.codeCopyY = codeCopyY
    self.findPanel = findPanel
    self.findPanelWidthPx = findPanelWidthPx
    self.findPanelHeightPx = findPanelHeightPx
    self.findPanelX = findPanelX
    self.findPanelY = findPanelY
    self.footer = footer
    self.footerWidthPx = footerWidthPx
    self.footerHeightPx = footerHeightPx
    self.footerX = footerX
    self.footerY = footerY
    self.backdropBottomRow = backdropBottomRow
    self.backdropBottomOffsetY = backdropBottomOffsetY
    self.backdropBottomHeightPx = backdropBottomHeightPx
    self.backdrop = backdrop
    self.backdropRow = backdropRow
    self.backdropOffsetY = backdropOffsetY
    self.backdropHeightPx = backdropHeightPx
    self.commands = commands
    self.tileX = tileX
    self.tileWidthPx = tileWidthPx
    self.pageAreaHeightPx = pageAreaHeightPx
    self.barHeightPx = barHeightPx
    self.slices = slices
    self.tileImage = tileImage
    self.previouslyPlaced = previouslyPlaced
    self.bar = bar
    self.progress = progress
    self.progressWidthPx = progressWidthPx
    self.paneWidthPx = paneWidthPx
    self.thumb = thumb
    self.thumbRow = thumbRow
    self.thumbOffsetY = thumbOffsetY
    self.thumbX = thumbX
    self.lastRow = lastRow
    self.cellWidthPx = cellWidthPx
    self.cellHeightPx = cellHeightPx
    self.progressHeightPx = progressHeightPx
    self.thumbWidthPx = thumbWidthPx
    self.thumbLengthPx = thumbLengthPx
  }
}

/// Pure: everything a frame writes to the terminal, as one string. Tested without a terminal.
///
/// One synchronized update: `commands` first, then each slice of a tile at `z=0` with placement id 1, cropped to its
/// rows, at the tiles' columns (`tileX`, `tileWidthPx`); the backdrop strip across the tiles' columns, when there is a
/// gap above the page, from the page area's top at `z=0`, and below a short page (placements 1 and 2, deleted when
/// their gap is 0), and in the margins left and right of the tiles down the page area (placements 3 and 4, deleted
/// when there is no margin); the bar at row 1, `barHeightPx` tall, `z=1`; the progress strip over the bar's bottom rows (from the row and
/// offset holding them, as a placement offset must stay inside its cell), cropped to `progressWidthPx`, `z=2`
/// (its placement is deleted when that is 0 or less, since a zero width means the whole image to the terminal); the
/// thumb, when there is one, `z=2`; the link footer, when there is one, placement 3 at `z=2`; the find panel, when find
/// is open, placement 4 at `z=3`, above them all; the code block copy button, when a block is hovered, placement 5 at `z=2`, under
/// the find panel (an image deleted takes its placements with it); a wide diagram sliding sideways, the shown part of its
/// picture over the tiles at `z=1` and its sideways indicator at `z=2`; while the diagram viewer is open, the shown part of its
/// picture at `z=1` (over the backdrop, which then covers the page area) and its zoom pill and close button at `z=3`. Tile
/// images placed before and not now lose their placement. Returns the output
/// and the tile images placed.
public func encodeFrame(_ input: FrameInput) -> (output: String, placed: Set<UInt32>) {
  var out = Kitty.beginSync + input.commands
  var placed: Set<UInt32> = []
  let tileWidth = input.tileWidthPx ?? input.paneWidthPx
  let (tileColumn, tileOffsetX) = cellPosition(ofPx: input.tileX, cellPx: input.cellWidthPx)
  for slice in input.slices {
    let id = input.tileImage(slice.tileIndex)
    placed.insert(id)
    out += Kitty.place(
      id: id, placement: 1, row: slice.row, column: tileColumn, srcX: 0, srcY: slice.srcY, srcW: tileWidth,
      srcH: slice.height, offsetX: tileOffsetX, offsetY: slice.offsetY, z: 0)
  }
  if let backdrop = input.backdrop {
    if input.backdropHeightPx > 0 {
      out += Kitty.place(
        id: backdrop, placement: 1, row: input.backdropRow, column: tileColumn, srcX: 0, srcY: 0, srcW: tileWidth,
        srcH: input.backdropHeightPx, offsetX: tileOffsetX, offsetY: input.backdropOffsetY, z: 0)
    } else {
      out += Kitty.deletePlacement(id: backdrop, placement: 1)
    }
    if input.backdropBottomHeightPx > 0 {
      out += Kitty.place(
        id: backdrop, placement: 2, row: input.backdropBottomRow, column: tileColumn, srcX: 0, srcY: 0,
        srcW: tileWidth, srcH: input.backdropBottomHeightPx, offsetX: tileOffsetX,
        offsetY: input.backdropBottomOffsetY, z: 0)
    } else {
      out += Kitty.deletePlacement(id: backdrop, placement: 2)
    }
    // The margins beside the tiles, down the whole page area: placements 3 (left) and 4 (right).
    let rightX = input.tileX + tileWidth
    for (placement, x, width) in [(UInt32(3), 0, input.tileX), (4, rightX, input.paneWidthPx - rightX)] {
      guard width > 0, input.pageAreaHeightPx > 0 else {
        out += Kitty.deletePlacement(id: backdrop, placement: placement)
        continue
      }
      let (column, offsetX) = cellPosition(ofPx: x, cellPx: input.cellWidthPx)
      out += Kitty.place(
        id: backdrop, placement: placement, row: input.backdropRow, column: column, srcX: 0, srcY: 0, srcW: width,
        srcH: input.pageAreaHeightPx, offsetX: offsetX, offsetY: input.backdropOffsetY, z: 0)
    }
  }
  out += Kitty.place(
    id: input.bar, placement: 1, row: 1, srcX: 0, srcY: 0, srcW: input.paneWidthPx, srcH: input.barHeightPx,
    offsetX: 0, offsetY: 0, z: 1)
  if input.progressWidthPx > 0 {
    let (row, offsetY) = cellPosition(ofPx: input.barHeightPx - input.progressHeightPx, cellPx: input.cellHeightPx)
    out += Kitty.place(
      id: input.progress, placement: 1, row: row, srcX: 0, srcY: 0, srcW: input.progressWidthPx,
      srcH: input.progressHeightPx, offsetX: 0, offsetY: offsetY, z: 2)
  } else {
    out += Kitty.deletePlacement(id: input.progress, placement: 1)
  }
  if let thumb = input.thumb {
    let (column, offsetX) = cellPosition(ofPx: input.thumbX, cellPx: input.cellWidthPx)
    out += Kitty.place(
      id: thumb, placement: 1, row: input.thumbRow, column: column, srcX: 0, srcY: 0, srcW: input.thumbWidthPx,
      srcH: input.thumbLengthPx, offsetX: offsetX, offsetY: input.thumbOffsetY, z: 2)
  }
  if let footer = input.footer, input.footerWidthPx > 0, input.footerHeightPx > 0 {
    let (row, offsetY) = cellPosition(ofPx: input.footerY, cellPx: input.cellHeightPx)
    let (column, offsetX) = cellPosition(ofPx: input.footerX, cellPx: input.cellWidthPx)
    out += Kitty.place(
      id: footer, placement: 3, row: row, column: column, srcX: 0, srcY: 0, srcW: input.footerWidthPx,
      srcH: input.footerHeightPx, offsetX: offsetX, offsetY: offsetY, z: 2)
  }
  if let panel = input.findPanel, input.findPanelWidthPx > 0, input.findPanelHeightPx > 0 {
    let (row, offsetY) = cellPosition(ofPx: input.findPanelY, cellPx: input.cellHeightPx)
    let (column, offsetX) = cellPosition(ofPx: input.findPanelX, cellPx: input.cellWidthPx)
    out += Kitty.place(
      id: panel, placement: 4, row: row, column: column, srcX: 0, srcY: 0, srcW: input.findPanelWidthPx,
      srcH: input.findPanelHeightPx, offsetX: offsetX, offsetY: offsetY, z: 3)
  }
  if let button = input.codeCopy, input.codeCopyWidthPx > 0, input.codeCopyHeightPx > 0 {
    let (row, offsetY) = cellPosition(ofPx: input.codeCopyY, cellPx: input.cellHeightPx)
    let (column, offsetX) = cellPosition(ofPx: input.codeCopyX, cellPx: input.cellWidthPx)
    out += Kitty.place(
      id: button, placement: 5, row: row, column: column, srcX: 0, srcY: 0, srcW: input.codeCopyWidthPx,
      srcH: input.codeCopyHeightPx, offsetX: offsetX, offsetY: offsetY, z: 2)
  }
  for (image, z) in [
    (input.blockSlide, 1), (input.blockSlideThumb, 2), (input.diagram, 1), (input.diagramControls, 3),
    (input.diagramClose, 3),
  ] {
    guard let image, image.widthPx > 0, image.heightPx > 0 else { continue }
    let (row, offsetY) = cellPosition(ofPx: image.y, cellPx: input.cellHeightPx)
    let (column, offsetX) = cellPosition(ofPx: image.x, cellPx: input.cellWidthPx)
    out += Kitty.place(
      id: image.id, placement: 1, row: row, column: column, srcX: image.sourceX, srcY: image.sourceY,
      srcW: image.widthPx, srcH: image.heightPx, offsetX: offsetX, offsetY: offsetY, z: z)
  }
  for id in input.previouslyPlaced.subtracting(placed).sorted() {
    out += Kitty.deletePlacement(id: id, placement: 1)
  }
  out += Kitty.endSync
  return (out, placed)
}

/// An image placed whole or in part: its id, the source rect shown, and the pane position of that rect's top-left
/// corner.
public struct FrameImage: Equatable, Sendable {
  public var id: UInt32
  public var sourceX, sourceY, widthPx, heightPx: Int
  public var x, y: Int

  public init(id: UInt32, sourceX: Int = 0, sourceY: Int = 0, widthPx: Int, heightPx: Int, x: Int, y: Int) {
    self.id = id
    self.sourceX = sourceX
    self.sourceY = sourceY
    self.widthPx = widthPx
    self.heightPx = heightPx
    self.x = x
    self.y = y
  }
}

/// Where the page area shows the page's own background instead of the terminal's: `topPx` rows from the area's top
/// (overscroll pulling the page's top down, at most `maxTopPx`), and `bottomPx` rows up from its bottom, starting
/// `bottomStartPx` down the area, when the page is shorter than the area. A page as tall as the area or taller gets
/// no bottom fill, even while pulled past its end.
public struct BackdropGaps: Equatable, Sendable {
  public var topPx, bottomStartPx, bottomPx: Int

  public init(topPx: Int, bottomStartPx: Int, bottomPx: Int) {
    self.topPx = topPx
    self.bottomStartPx = bottomStartPx
    self.bottomPx = bottomPx
  }
}

/// The gaps for a page `pageHeightPx` tall shown from `offsetPx` (negative while pulled down) in an area
/// `viewHeightPx` tall.
public func backdropGaps(offsetPx: Int, viewHeightPx: Int, pageHeightPx: Int, maxTopPx: Int) -> BackdropGaps {
  let top = offsetPx < 0 ? min(-offsetPx, maxTopPx) : 0
  guard viewHeightPx > 0, pageHeightPx > 0, pageHeightPx < viewHeightPx else {
    return BackdropGaps(topPx: top, bottomStartPx: viewHeightPx, bottomPx: 0)
  }
  // The page's end, in the area: clamped so an offset of any size stays inside it.
  let end = min(max(pageHeightPx - offsetPx, 0), viewHeightPx)
  return BackdropGaps(topPx: top, bottomStartPx: end, bottomPx: viewHeightPx - end)
}

/// How wide the backdrop image is in a pane `paneWidthPx` wide whose tiles cover `tileColumns`: as wide as the widest
/// part it fills, a margin beside the tiles or a gap across them (`encodeFrame`).
public func backdropWidthPx(paneWidthPx: Int, tileColumns: Range<Int>) -> Int {
  max(1, tileColumns.lowerBound, paneWidthPx - tileColumns.upperBound, tileColumns.count)
}

/// The 1-based terminal row or column holding pixel `px` (0-based from the pane's edge), and how far into it `px` is.
public func cellPosition(ofPx px: Int, cellPx: Int) -> (cell: Int, offset: Int) {
  guard cellPx > 0 else { return (1, max(0, px)) }
  let px = max(0, px)
  return (px / cellPx + 1, px % cellPx)
}

/// The screen of a pane too small to draw in: no placements, and `rexmd: pane too small` in row 1, cut to `columns`.
public func tooSmallScreen(columns: Int) -> String {
  let message = String("rexmd: pane too small".prefix(max(0, columns)))
  return Kitty.beginSync + Kitty.deleteAllPlacements() + "\u{1b}[2J\u{1b}[1;1H" + message + Kitty.endSync
}

/// The page area of a viewer whose file is gone: `File not found` in `color`, centred in the rows below the bar and cut
/// to the pane's width. Cell text, so it shows where no tile is placed.
public func fileNotFoundNotice(geometry: ViewerGeometry, color: RGB) -> String {
  let columns = max(0, geometry.pane.columns)
  let message = String("File not found".prefix(columns))
  let row = geometry.firstPageRow + max(0, geometry.pane.rows - geometry.firstPageRow) / 2
  let column = (columns - message.count) / 2 + 1
  return "\u{1b}[\(row);\(column)H\u{1b}[38;2;\(color.r);\(color.g);\(color.b)m\(message)\u{1b}[39m"
}
