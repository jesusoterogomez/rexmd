import RexmdTerminal

/// Where the viewer's parts go in a pane: row 1 is the bar, rows 2 to the last row are the page.
public struct ViewerGeometry: Equatable, Sendable {
  public let pane: PaneSize

  public init(pane: PaneSize) {
    self.pane = pane
  }

  public var cellWidthPx: Int { pane.cellWidthPx }
  public var cellHeightPx: Int { pane.cellHeightPx }
  /// The terminal row the page starts on.
  public var firstPageRow: Int { 2 }
  /// The page area's height: every row below the bar.
  public var viewHeightPx: Int { max(0, pane.rows - 1) * cellHeightPx }
  /// Fewer than 4 rows or narrower than 120 px: the viewer shows a one-line message instead of the page.
  public var isTooSmall: Bool { pane.rows < 4 || pane.widthPx < 120 }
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
  /// The bar is one cell tall.
  public var cellHeightPx: Int
  /// The progress strip's height: it covers the bar's bottom rows.
  public var progressHeightPx: Int
  public var thumbWidthPx: Int
  public var thumbLengthPx: Int
  /// Commands written first inside the update, such as transmissions of the tiles placed and deletes of the images
  /// they replace, so the terminal shows the change in one step.
  public var commands: String

  public init(
    slices: [Slice], tileImage: @escaping (Int) -> UInt32, previouslyPlaced: Set<UInt32>, bar: UInt32, progress: UInt32,
    progressWidthPx: Int, paneWidthPx: Int, thumb: UInt32?, thumbRow: Int, thumbOffsetY: Int, thumbX: Int, lastRow: Int,
    cellWidthPx: Int = 0, cellHeightPx: Int = 0, progressHeightPx: Int = 0, thumbWidthPx: Int = 0,
    thumbLengthPx: Int = 0, commands: String = ""
  ) {
    self.commands = commands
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
/// One synchronized update: `commands` first, then each slice of a tile at `z=0` with placement id 1, cropped to its rows and the pane's
/// width; the bar at row 1, `z=1`; the progress strip over the bar's bottom rows, cropped to `progressWidthPx`, `z=2`
/// (its placement is deleted when that is 0 or less, since a zero width means the whole image to the terminal); the
/// thumb, when there is one, `z=2`. Tile images placed before and not now lose their placement. Returns the output
/// and the tile images placed.
public func encodeFrame(_ input: FrameInput) -> (output: String, placed: Set<UInt32>) {
  var out = Kitty.beginSync + input.commands
  var placed: Set<UInt32> = []
  for slice in input.slices {
    let id = input.tileImage(slice.tileIndex)
    placed.insert(id)
    out += Kitty.place(
      id: id, placement: 1, row: slice.row, srcX: 0, srcY: slice.srcY, srcW: input.paneWidthPx, srcH: slice.height,
      offsetX: 0, offsetY: slice.offsetY, z: 0)
  }
  out += Kitty.place(
    id: input.bar, placement: 1, row: 1, srcX: 0, srcY: 0, srcW: input.paneWidthPx, srcH: input.cellHeightPx,
    offsetX: 0, offsetY: 0, z: 1)
  if input.progressWidthPx > 0 {
    out += Kitty.place(
      id: input.progress, placement: 1, row: 1, srcX: 0, srcY: 0, srcW: input.progressWidthPx,
      srcH: input.progressHeightPx, offsetX: 0, offsetY: max(0, input.cellHeightPx - input.progressHeightPx), z: 2)
  } else {
    out += Kitty.deletePlacement(id: input.progress, placement: 1)
  }
  if let thumb = input.thumb {
    let (column, offsetX) = cellPosition(ofPx: input.thumbX, cellPx: input.cellWidthPx)
    out += Kitty.place(
      id: thumb, placement: 1, row: input.thumbRow, column: column, srcX: 0, srcY: 0, srcW: input.thumbWidthPx,
      srcH: input.thumbLengthPx, offsetX: offsetX, offsetY: input.thumbOffsetY, z: 2)
  }
  for id in input.previouslyPlaced.subtracting(placed).sorted() {
    out += Kitty.deletePlacement(id: id, placement: 1)
  }
  out += Kitty.endSync
  return (out, placed)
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
