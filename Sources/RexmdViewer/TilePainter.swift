import CoreGraphics
import Foundation
import RexmdLayout
import RexmdRender

/// Makes tiles, redrawing only what changed when it can.
///
/// It keeps the pixels of the tiles it made most recently and, for each, the rows whose pixels changed since
/// (`markChanged`, fed every invalidation: selection, highlighting, images). A kept tile is made again by copying its
/// old pixels and drawing only the changed rows, which for a selection drag is a line or two instead of the whole
/// tile; any other tile is drawn whole. The kept pixels take at most `budgetBytes`.
///
/// The pixels kept are the tile's own shared memory, still mapped after the terminal was handed it, so keeping a tile
/// copies nothing; a copy took about a quarter of a tile's time on the frame path. Kept memory is only ever read: a
/// tile made again is written into its new object, which then replaces the kept one. Memory no longer kept is
/// unmapped with `releaseSharedObject`.
@MainActor final class TilePainter {
  private struct Kept {
    var page: ObjectIdentifier
    var originX: Int
    var widthPx: Int
    var pixels: SharedObject
    var changed: [Range<Int>] = []
    var lastUsed: Int
  }

  private var kept: [TileKey: Kept] = [:]
  private var uses = 0
  private let budgetBytes: Int
  /// Tiles made by drawing only their changed rows, and tiles drawn whole.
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

  /// Draws tile `key` of `page`, its columns from `originX`, into `object` (`widthPx` by `TileRasterizer.tileHeightPx`,
  /// four bytes a pixel), and takes the object over: it is kept as the tile's pixels, or unmapped when it cannot be
  /// kept. `isBackgroundFilled` says the object already holds the page's background everywhere (`TileRasterizer.draw`).
  func paint(
    page: Page, key: TileKey, originX: Int = 0, widthPx: Int, into object: SharedObject, isBackgroundFilled: Bool
  ) {
    let bytes = widthPx * TileRasterizer.tileHeightPx * 4
    uses += 1
    if let entry = kept[key], entry.page == ObjectIdentifier(page), entry.originX == originX, entry.widthPx == widthPx {
      object.memory.copyMemory(from: entry.pixels.memory, byteCount: bytes)
      for rows in Self.merged(entry.changed) {
        TileRasterizer.drawRows(
          rows, page: page, index: key.index, originX: originX, widthPx: widthPx, into: object.memory)
      }
      partialCount += 1
    } else {
      TileRasterizer.draw(
        page: page, index: key.index, originX: originX, widthPx: widthPx, into: object.memory,
        isBackgroundFilled: isBackgroundFilled)
      wholeCount += 1
    }
    keep(object, bytes: bytes, key: key, page: page, originX: originX, widthPx: widthPx)
  }

  /// Forgets the kept pixels of every tile not in `visible`. Pixels change (selection, highlighting, images) almost
  /// only where the reader looks, so tiles on screen are the ones worth keeping; this keeps the pixels of a few tiles.
  func keepOnly(_ visible: Set<TileKey>) {
    for (key, entry) in kept where !visible.contains(key) {
      releaseSharedObject(entry.pixels)
      kept[key] = nil
    }
  }

  /// The bytes of tile pixels kept.
  var keptBytes: Int { kept.values.reduce(0) { $0 + $1.pixels.bytes } }

  /// Forgets every kept tile, as when every tile is deleted.
  func removeAll() {
    for entry in kept.values { releaseSharedObject(entry.pixels) }
    kept.removeAll()
  }

  private func keep(_ object: SharedObject, bytes: Int, key: TileKey, page: Page, originX: Int, widthPx: Int) {
    if let old = kept.removeValue(forKey: key) { releaseSharedObject(old.pixels) }
    guard bytes <= budgetBytes else {
      releaseSharedObject(object)
      return
    }
    while (kept.count + 1) * bytes > budgetBytes,
      let oldest = kept.min(by: { $0.value.lastUsed < $1.value.lastUsed })
    {
      releaseSharedObject(oldest.value.pixels)
      kept[oldest.key] = nil
    }
    kept[key] = Kept(page: ObjectIdentifier(page), originX: originX, widthPx: widthPx, pixels: object, lastUsed: uses)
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
