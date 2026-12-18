import CoreGraphics
import RexmdLayout

extension TileRasterizer {
  /// Draws only pixel rows `rows` of tile `index` of `page` into `buffer`, which holds the whole tile as `draw` writes
  /// it; the other rows are left as they are. The rows come out exactly as `draw` would draw them, since a tile's
  /// edge can fall anywhere on the page too: so a tile whose earlier pixels are in `buffer` and whose change lies within
  /// `rows` is brought up to date at the cost of those rows only. `originX` and `widthPx` are the tile's columns, as
  /// given to `draw`.
  @MainActor public static func drawRows(
    _ rows: Range<Int>, page: Page, index: Int, originX: Int = 0, widthPx: Int, into buffer: UnsafeMutableRawPointer
  ) {
    let rows = rows.clamped(to: 0..<tileHeightPx)
    guard widthPx > 0, index >= 0, !rows.isEmpty else { return }
    let rowBytes = widthPx * 4
    let context = topDownContext(data: buffer + rows.lowerBound * rowBytes, widthPx: widthPx, heightPx: rows.count)
    let rect = CGRect(x: originX, y: index * tileHeightPx + rows.lowerBound, width: widthPx, height: rows.count)
    page.draw(rect: rect, in: context)
  }

  /// The rows of tile `index` that `rect` (page pixels) covers, widened to whole pixels; empty when it misses the tile.
  public static func rows(of rect: CGRect, inTile index: Int) -> Range<Int> {
    guard rect.width > 0, rect.height > 0, rect.minY.isFinite, rect.maxY.isFinite else { return 0..<0 }
    let top = CGFloat(index * tileHeightPx)
    let first = Int(max(0, min(CGFloat(tileHeightPx), (rect.minY - top).rounded(.down))))
    let end = Int(max(0, min(CGFloat(tileHeightPx), (rect.maxY - top).rounded(.up))))
    return first..<max(first, end)
  }
}
