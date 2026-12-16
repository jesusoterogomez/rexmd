import CoreGraphics
import Foundation
import RexmdLayout
import RexmdRender
import Testing

// Serialized so the timing test does not share the processor with the other tests of this suite.
@MainActor @Suite(.serialized) struct TileRasterizerTests {
  @Test func tileCount() {
    #expect(TileRasterizer.tileCount(pageHeightPx: 0) == 1)
    #expect(TileRasterizer.tileCount(pageHeightPx: 512) == 1)
    #expect(TileRasterizer.tileCount(pageHeightPx: 513) == 2)
  }

  @Test func tileIndexesIntersectingARect() {
    #expect(TileRasterizer.tileIndexes(intersecting: CGRect(x: 0, y: 500, width: 100, height: 30)) == 0..<2)
    #expect(TileRasterizer.tileIndexes(intersecting: CGRect(x: 0, y: 512, width: 100, height: 512)) == 1..<2)
    #expect(TileRasterizer.tileIndexes(intersecting: CGRect(x: 0, y: 500, width: 100, height: 0)).isEmpty)
    #expect(TileRasterizer.tileIndexes(intersecting: CGRect(x: 0, y: 500, width: 100, height: -30)).isEmpty)
    #expect(TileRasterizer.tileIndexes(intersecting: CGRect(x: 0, y: -100, width: 100, height: 50)).isEmpty)
  }

  @Test func tilesStitchToTheWholePage() async {
    let p = await settledSamplePage(theme: .fallbackDark)  // sample.md at 1200 px
    let whole = bitmap(width: 1200, height: 1024)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: 1024), in: whole)
    var stitched = [UInt8](repeating: 0, count: 1200 * 1024 * 4)
    stitched.withUnsafeMutableBytes { raw in
      TileRasterizer.draw(page: p, index: 0, widthPx: 1200, into: raw.baseAddress!)
      TileRasterizer.draw(page: p, index: 1, widthPx: 1200, into: raw.baseAddress! + 1200 * 512 * 4)
    }
    #expect(stitched == bytes(of: whole))
  }

  /// Tile buffers are reused, so a tile overwrites every byte, with opaque RGBA in that byte order, even past the
  /// end of the page.
  @Test func tileWritesEveryPixelAsOpaqueRGBA() {
    let p = samplePage(theme: .fallbackDark)
    p.ensureLayout(throughY: .infinity)
    let last = TileRasterizer.tileCount(pageHeightPx: p.heightPx) - 1
    let byteCount = 1200 * TileRasterizer.tileHeightPx * 4
    var zeros = [UInt8](repeating: 0, count: byteCount), ones = [UInt8](repeating: 0xFF, count: byteCount)
    var beyond = [UInt8](repeating: 0x7F, count: byteCount)
    zeros.withUnsafeMutableBytes { TileRasterizer.draw(page: p, index: last, widthPx: 1200, into: $0.baseAddress!) }
    ones.withUnsafeMutableBytes { TileRasterizer.draw(page: p, index: last, widthPx: 1200, into: $0.baseAddress!) }
    beyond.withUnsafeMutableBytes {
      TileRasterizer.draw(page: p, index: last + 1, widthPx: 1200, into: $0.baseAddress!)
    }
    #expect(zeros == ones)
    let background = Theme.fallbackDark.background
    let pixel = [background.r, background.g, background.b, 255]
    #expect(beyond == [[UInt8]](repeating: pixel, count: byteCount / 4).flatMap { $0 })
  }

  @Test func matchesReference() async throws {
    for (name, theme) in [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)] {
      try expectMatchesReference(tile(await settledSamplePage(theme: theme), 0), "sample-\(name)-0.png", tolerance: 2)
    }
  }

  /// No single tile may hold a frame for more than 4 ms. The median of single draws, so a draw slowed by other work on
  /// the machine does not decide the result.
  @Test func tileCostIsWithinBudget() async {
    let p = await settledSamplePage(theme: .fallbackDark, widthPx: 2400)
    var buffer = [UInt8](repeating: 0, count: 2400 * 512 * 4)
    let clock = ContinuousClock()
    var times: [Duration] = []
    for _ in 0..<21 {
      times.append(
        clock.measure {
          buffer.withUnsafeMutableBytes {
            TileRasterizer.draw(page: p, index: 0, widthPx: 2400, into: $0.baseAddress!)
          }
        })
    }
    let median = times.sorted()[times.count / 2]
    #expect(median < .milliseconds(4), "the median tile took \(median)")
  }
}
