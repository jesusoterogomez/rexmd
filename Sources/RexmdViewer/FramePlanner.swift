/// One placement of part of an uploaded tile: take `height` pixel rows of tile `tileIndex` starting at source row
/// `srcY`, and place them with the cursor on terminal row `row` (1-based), shifted down `offsetY` pixels inside that
/// cell row (`0 ..< cellHeightPx`).
public struct Slice: Equatable, Sendable {
  public var tileIndex, srcY, height, row, offsetY: Int

  public init(tileIndex: Int, srcY: Int, height: Int, row: Int, offsetY: Int) {
    self.tileIndex = tileIndex
    self.srcY = srcY
    self.height = height
    self.row = row
    self.offsetY = offsetY
  }
}

/// The slices that show the page from `offsetPx` down through a view `viewHeightPx` tall whose top is
/// `firstRowOffsetPx` pixels down terminal row `firstRow` (`0 ..< cellHeightPx`; the view may start part-way down a
/// row, under a bar taller than one). Tile `i` holds page rows `i * tileHeightPx ..< (i + 1) * tileHeightPx`; the last
/// one stops at the page end.
///
/// `offsetPx` may be negative or beyond the end (overscroll); the uncovered part of the view gets no slice.
/// Any `Int` offset is safe: an offset that leaves the page out of view returns no slices. A page, view, tile or cell
/// height of 0 or less returns no slices. Slices come top to bottom, are contiguous on the page and in the view, and
/// each has a positive height with `srcY + height <= tileHeightPx`.
public func planFrame(
  offsetPx: Int, viewHeightPx: Int, pageHeightPx: Int, tileHeightPx: Int, cellHeightPx: Int, firstRow: Int,
  firstRowOffsetPx: Int = 0
) -> [Slice] {
  guard viewHeightPx > 0, pageHeightPx > 0, tileHeightPx > 0, cellHeightPx > 0, offsetPx < pageHeightPx else { return [] }
  // The visible page rows, `start ..< end`. `pageHeightPx - viewHeightPx` cannot overflow (both are positive), and
  // `offsetPx + viewHeightPx` is only computed when it is at most `pageHeightPx`.
  let start = max(offsetPx, 0)
  let end = offsetPx > pageHeightPx - viewHeightPx ? pageHeightPx : offsetPx + viewHeightPx
  guard end > start else { return [] }

  var slices: [Slice] = []
  slices.reserveCapacity((end - 1) / tileHeightPx - start / tileHeightPx + 1)
  var y = start
  while y < end {
    let tileIndex = y / tileHeightPx
    let srcY = y - tileIndex * tileHeightPx
    let height = min(tileHeightPx - srcY, end - y)
    // Lies in `0 ..< viewHeightPx`, since `end <= offsetPx + viewHeightPx`; counted from the top of `firstRow`.
    let viewY = y - offsetPx + firstRowOffsetPx
    let cellRow = viewY / cellHeightPx
    slices.append(Slice(tileIndex: tileIndex, srcY: srcY, height: height, row: firstRow + cellRow, offsetY: viewY - cellRow * cellHeightPx))
    y += height
  }
  return slices
}
