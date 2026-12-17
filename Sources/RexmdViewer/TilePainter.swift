import CoreGraphics
import Foundation
import RexmdLayout
import RexmdRender

/// Makes tiles, redrawing only what changed when it can.
///
/// It keeps a copy of the pixels of the tiles it made most recently and, for each, the rows whose pixels changed since
/// (`markChanged`, fed every invalidation: selection, highlighting, images). A kept tile is made again by copying its
/// old pixels and drawing only the changed rows, which for a selection drag is a line or two instead of the whole
/// tile; any other tile is drawn whole. The copies take at most `budgetBytes`.
@MainActor final class TilePainter {
  private struct Kept {
    var page: ObjectIdentifier
    var widthPx: Int
    var pixels: UnsafeMutableRawPointer
    var changed: [Range<Int>] = []
    var lastUsed: Int
  }

  private var kept: [TileKey: Kept] = [:]
  private var uses = 0
  private let budgetBytes: Int
  /// Tiles made by drawing only their changed rows, and tiles drawn whole, for the debug state.
  private(set) var partialCount = 0, wholeCount = 0

  init(budgetBytes: Int = 24_000_000) {
    self.budgetBytes = budgetBytes
  }

  /// The pixels of `rects` (page pixels) on page `pageIndex` changed.
  func markChanged(_ rects: [CGRect], pageIndex: Int) {
    for rect in rects {
      for index in TileRasterizer.tileIndexes(intersecting: rect) {
        let key = TileKey(page: pageIndex, index: index)
        guard kept[key] != nil else { continue }
        let rows = TileRasterizer.rows(of: rect, inTile: index)
        if !rows.isEmpty { kept[key]?.changed.append(rows) }
      }
    }
  }

  /// Draws tile `key` of `page` into `buffer` (`widthPx` by `TileRasterizer.tileHeightPx`, four bytes a pixel).
  func paint(page: Page, key: TileKey, widthPx: Int, into buffer: UnsafeMutableRawPointer) {
    let bytes = widthPx * TileRasterizer.tileHeightPx * 4
    uses += 1
    if var entry = kept[key], entry.page == ObjectIdentifier(page), entry.widthPx == widthPx {
      buffer.copyMemory(from: entry.pixels, byteCount: bytes)
      for rows in Self.merged(entry.changed) {
        TileRasterizer.drawRows(rows, page: page, index: key.index, widthPx: widthPx, into: buffer)
      }
      entry.pixels.copyMemory(from: buffer, byteCount: bytes)
      entry.changed = []
      entry.lastUsed = uses
      kept[key] = entry
      partialCount += 1
      return
    }
    TileRasterizer.draw(page: page, index: key.index, widthPx: widthPx, into: buffer)
    wholeCount += 1
    keep(buffer, bytes: bytes, key: key, page: page, widthPx: widthPx)
  }

  /// Forgets the kept pixels of every tile not in `visible`. Pixels change (selection, highlighting, images) almost
  /// only where the reader looks, so tiles on screen are the ones worth keeping; this keeps the copies to a few tiles.
  func keepOnly(_ visible: Set<TileKey>) {
    for key in kept.keys where !visible.contains(key) {
      kept[key]?.pixels.deallocate()
      kept[key] = nil
    }
  }

  /// The bytes of tile pixels kept, for the debug state.
  var keptBytes: Int { kept.values.reduce(0) { $0 + $1.widthPx * TileRasterizer.tileHeightPx * 4 } }

  /// Forgets every kept tile, as when every tile is deleted.
  func removeAll() {
    for entry in kept.values { entry.pixels.deallocate() }
    kept.removeAll()
  }

  private func keep(_ buffer: UnsafeMutableRawPointer, bytes: Int, key: TileKey, page: Page, widthPx: Int) {
    guard bytes <= budgetBytes else { return }
    if let old = kept.removeValue(forKey: key) { old.pixels.deallocate() }
    while (kept.count + 1) * bytes > budgetBytes,
      let oldest = kept.min(by: { $0.value.lastUsed < $1.value.lastUsed })
    {
      oldest.value.pixels.deallocate()
      kept[oldest.key] = nil
    }
    let pixels = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16)
    pixels.copyMemory(from: buffer, byteCount: bytes)
    kept[key] = Kept(page: ObjectIdentifier(page), widthPx: widthPx, pixels: pixels, lastUsed: uses)
  }

  /// `ranges` sorted, with overlapping or touching ranges joined.
  nonisolated static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
    var result: [Range<Int>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
      if let last = result.last, range.lowerBound <= last.upperBound {
        result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        result.append(range)
      }
    }
    return result
  }
}
