import CoreGraphics
import Foundation
import RexmdLayout
import RexmdRender
import Testing

/// Tiles of a wide pane cover only the page's drawn columns (`Page.drawnColumns`); the rest shows the page's background
/// from another image. So nothing may be drawn outside those columns, and a tile of them must match those columns of
/// the whole-width tile.
@MainActor @Suite struct TileColumnsTests {
  static let widthPx = 4560

  @Test(.timeLimit(.minutes(1))) func nothingIsDrawnOutsideTheDrawnColumns() async throws {
    let page = try await settledSamplePage(theme: .fallbackDark, widthPx: Self.widthPx)
    let columns = page.drawnColumns
    #expect(columns.count < Self.widthPx / 2)
    // A selection over everything draws across whole lines too.
    for selection in [nil, NSRange(location: 0, length: 100_000)] {
      page.selection = selection
      for index in 0..<TileRasterizer.tileCount(pageHeightPx: page.heightPx) {
        var whole = [UInt8](repeating: 0, count: Self.widthPx * TileRasterizer.tileHeightPx * 4)
        whole.withUnsafeMutableBytes {
          TileRasterizer.draw(page: page, index: index, widthPx: Self.widthPx, into: $0.baseAddress!)
        }
        let background = Theme.fallbackDark.background
        var outside = 0
        for y in 0..<TileRasterizer.tileHeightPx {
          for x in 0..<Self.widthPx where !columns.contains(x) {
            let at = (y * Self.widthPx + x) * 4
            if whole[at] != background.r || whole[at + 1] != background.g || whole[at + 2] != background.b {
              outside += 1
            }
          }
        }
        #expect(outside == 0, "tile \(index), selection \(String(describing: selection))")
      }
    }
  }

  @Test(.timeLimit(.minutes(1))) func aTileOfTheDrawnColumnsMatchesThoseColumnsOfTheWholeTile() async throws {
    let page = try await settledSamplePage(theme: .fallbackDark, widthPx: Self.widthPx)
    let columns = page.drawnColumns
    page.selection = NSRange(location: 10, length: 300)
    for index in 0..<TileRasterizer.tileCount(pageHeightPx: page.heightPx) {
      var whole = [UInt8](repeating: 0, count: Self.widthPx * TileRasterizer.tileHeightPx * 4)
      whole.withUnsafeMutableBytes {
        TileRasterizer.draw(page: page, index: index, widthPx: Self.widthPx, into: $0.baseAddress!)
      }
      var part = [UInt8](repeating: 0x7F, count: columns.count * TileRasterizer.tileHeightPx * 4)
      part.withUnsafeMutableBytes {
        TileRasterizer.draw(
          page: page, index: index, originX: columns.lowerBound, widthPx: columns.count, into: $0.baseAddress!)
      }
      var expected: [UInt8] = []
      for y in 0..<TileRasterizer.tileHeightPx {
        let row = (y * Self.widthPx + columns.lowerBound) * 4
        expected += whole[row..<(row + columns.count * 4)]
      }
      expectAlike(part, expected, "tile \(index)")
      // Rows redrawn in place come out the same too.
      var patched = part
      patched.withUnsafeMutableBytes {
        TileRasterizer.drawRows(
          40..<300, page: page, index: index, originX: columns.lowerBound, widthPx: columns.count,
          into: $0.baseAddress!)
      }
      expectAlike(patched, part, "tile \(index), rows redrawn")
    }
  }

  /// Glyph antialiasing can round a channel by one level differently in another context: allows that, nothing more,
  /// and only on a few pixels (as `TileBandTests` does).
  private func expectAlike(_ a: [UInt8], _ b: [UInt8], _ note: String) {
    guard a != b else { return }
    #expect(a.count == b.count, "\(note): sizes differ")
    let deltas = zip(a, b).map { abs(Int($0) - Int($1)) }
    let off = deltas.filter { $0 > 0 }.count
    #expect((deltas.max() ?? 0) <= 2 && off < 100, "\(note): \(off) channels differ, by up to \(deltas.max() ?? 0)")
  }
}
