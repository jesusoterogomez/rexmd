import CoreGraphics
import RexmdLayout

extension TileRasterizer {
  /// Draws the picture of a wide code block that slides sideways (`Page.drawCodeSlide`): columns `columns` of block
  /// `block`'s code at every offset side by side, down page rows `rows`, into `buffer`, which must hold
  /// `columns.count * rows.count * 4` bytes, in the pixel format of tiles. Shown from column `offset -
  /// columns.lowerBound`, it is what the tiles show in the block's strip (`Page.codeSlideStrip`) at `offset`, pixel for
  /// pixel, without the sideways indicator.
  @MainActor public static func drawCodeSlide(
    page: Page, block: Int, columns: Range<Int>, rows: Range<Int>, into buffer: UnsafeMutableRawPointer
  ) {
    guard !columns.isEmpty, !rows.isEmpty else { return }
    let context = topDownContext(data: buffer, widthPx: columns.count, heightPx: rows.count)
    page.drawCodeSlide(block, columns: columns, rows: rows, in: context)
  }
}
