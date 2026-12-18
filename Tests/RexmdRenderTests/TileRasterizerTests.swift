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

  // The tests that wait for `settledSamplePage` have a time limit, as that wait has none: a lost callback fails the test
  // instead of hanging the run.
  @Test(.timeLimit(.minutes(1))) func tilesStitchToTheWholePage() async throws {
    let p = try await settledSamplePage(theme: .fallbackDark)  // sample.md at 1200 px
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
  @Test func tileWritesEveryPixelAsOpaqueRGBA() throws {
    let p = try samplePage(theme: .fallbackDark)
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

  /// Text is drawn without font smoothing, whatever the user's preference, so a tile's pixels depend only on the page.
  @Test(.timeLimit(.minutes(1))) func drawingATileTwiceGivesTheSameBytes() async throws {
    let p = try await settledSamplePage(theme: .fallbackDark)
    for index in 0..<TileRasterizer.tileCount(pageHeightPx: p.heightPx) {
      #expect(tile(p, index) == tile(p, index), "tile \(index)")
    }
  }

  /// A tile drawn into memory already holding the page's background, as the viewer's tile objects are filled ahead of
  /// time, is the same, byte for byte, as one drawn into any memory: images, tables, code, quotes and the empty part
  /// past the end of the page alike.
  @Test(.timeLimit(.minutes(1))) func aTileDrawnOnItsFilledBackgroundIsTheSame() async throws {
    for (name, theme) in [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)] {
      let p = try await settledSamplePage(theme: theme)
      let byteCount = 1200 * TileRasterizer.tileHeightPx * 4
      for index in 0...TileRasterizer.tileCount(pageHeightPx: p.heightPx) {
        var filled = [UInt8](repeating: 0, count: byteCount)
        filled.withUnsafeMutableBytes {
          TileRasterizer.fill($0.baseAddress!, with: TileRasterizer.backgroundPattern(of: theme), bytes: byteCount)
          TileRasterizer.draw(page: p, index: index, widthPx: 1200, into: $0.baseAddress!, isBackgroundFilled: true)
        }
        let same = filled == tile(p, index).bytes
        #expect(same, "\(name) tile \(index)")
      }
    }
  }

  /// Every tile matches its reference, and no reference is left for a tile the page no longer has.
  @Test(.timeLimit(.minutes(1))) func matchesReference() async throws {
    for (name, theme) in [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)] {
      let p = try await settledSamplePage(theme: theme)
      let count = TileRasterizer.tileCount(pageHeightPx: p.heightPx)
      for index in 0..<count {
        try expectMatchesReference(tile(p, index), "sample-\(name)-\(index).png", tolerance: 2)
      }
      for stale in try staleReferences(in: referencesDirectory, prefix: "sample-\(name)-", tileCount: count) {
        if isRecordingReferences {
          try removeIfPresent(referencesDirectory.appendingPathComponent(stale))
          Issue.record("Removed \(stale): the \(name) page has \(count) tiles")
        } else {
          Issue.record("\(stale) is a reference for a tile the \(name) page, with \(count) tiles, does not have")
        }
      }
    }
  }

  /// No single tile may hold a frame for more than 4 ms. Each tile's median of single draws, so a draw slowed by other
  /// work on the machine does not decide the result; the slowest tile's median must be within the budget.
  @Test(.timeLimit(.minutes(1))) func tileCostIsWithinBudget() async throws {
    let p = try await settledSamplePage(theme: .fallbackDark, widthPx: 2400)
    var buffer = [UInt8](repeating: 0, count: 2400 * 512 * 4)
    let clock = ContinuousClock()
    var medians: [Duration] = []
    for index in 0..<TileRasterizer.tileCount(pageHeightPx: p.heightPx) {
      var times: [Duration] = []
      for _ in 0..<21 {
        times.append(
          clock.measure {
            buffer.withUnsafeMutableBytes {
              TileRasterizer.draw(page: p, index: index, widthPx: 2400, into: $0.baseAddress!)
            }
          })
      }
      medians.append(times.sorted()[times.count / 2])
    }
    #expect(medians.max()! < timingLimit(.milliseconds(4)), "median per tile: \(medians)")
  }
}
