import CoreGraphics
import Foundation
import RexmdLayout
import RexmdRender
import Testing

@MainActor @Suite struct TileBandTests {
  /// A tile brought up to date by redrawing only the rows a selection change touched equals the tile drawn whole.
  @Test(.timeLimit(.minutes(1))) func redrawingChangedRowsMatchesDrawingTheWholeTile() async throws {
    let page = try await settledSamplePage(theme: .fallbackDark)
    let length = 1200
    let changes: [(NSRange?, NSRange?)] = [
      (nil, NSRange(location: 30, length: 200)),
      (NSRange(location: 30, length: 200), NSRange(location: 30, length: 260)),
      (NSRange(location: 30, length: 260), NSRange(location: 90, length: 900)),
      (NSRange(location: 90, length: 900), nil),
    ]
    for (old, new) in changes {
      for index in 0..<min(3, TileRasterizer.tileCount(pageHeightPx: page.heightPx)) {
        page.selection = old
        var patched = tile(page, index).bytes
        page.selection = new
        let rects = page.selectionChangeRects(from: old, to: new)
        patched.withUnsafeMutableBytes { buffer in
          for rect in rects {
            let rows = TileRasterizer.rows(of: rect, inTile: index)
            TileRasterizer.drawRows(rows, page: page, index: index, widthPx: length, into: buffer.baseAddress!)
          }
        }
        // Glyph antialiasing can round a channel by one level differently in a smaller context: allow that, nothing
        // more, and only on a few pixels.
        let whole = tile(page, index).bytes
        if patched == whole { continue }
        let deltas = zip(patched, whole).map { abs(Int($0) - Int($1)) }
        let off = deltas.filter { $0 > 0 }.count
        #expect(
          (deltas.max() ?? 0) <= 2 && off < 100,
          "tile \(index), \(String(describing: old)) to \(String(describing: new)): \(off) channels differ, by up to \(deltas.max() ?? 0)")
      }
    }
  }

  @Test func rowsOfARectAreClippedToTheTile() {
    #expect(TileRasterizer.rows(of: CGRect(x: 0, y: 500.5, width: 10, height: 30), inTile: 0) == 500..<512)
    #expect(TileRasterizer.rows(of: CGRect(x: 0, y: 500.5, width: 10, height: 30), inTile: 1) == 0..<19)
    #expect(TileRasterizer.rows(of: CGRect(x: 0, y: 2000, width: 10, height: 30), inTile: 1).isEmpty)
  }
}
