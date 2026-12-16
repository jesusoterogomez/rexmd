import RexmdViewer
import Testing

@Suite struct FramePlannerTests {
  @Test func planAtTop() {
    #expect(planFrame(offsetPx: 0, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
      == [Slice(tileIndex: 0, srcY: 0, height: 512, row: 2, offsetY: 0), Slice(tileIndex: 1, srcY: 0, height: 388, row: 19, offsetY: 2)])
  }

  @Test func planMidTile() {
    let s = planFrame(offsetPx: 700, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
    #expect(s.first == Slice(tileIndex: 1, srcY: 188, height: 324, row: 2, offsetY: 0))
    #expect(s.map(\.height).reduce(0, +) == 900)
  }

  @Test func pageShorterThanView() {
    #expect(planFrame(offsetPx: 0, viewHeightPx: 900, pageHeightPx: 200, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
      == [Slice(tileIndex: 0, srcY: 0, height: 200, row: 2, offsetY: 0)])
  }

  @Test func overscrollLeavesAGap() {
    let top = planFrame(offsetPx: -45, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
    #expect(top.first == Slice(tileIndex: 0, srcY: 0, height: 512, row: 3, offsetY: 15))
    let bottom = planFrame(offsetPx: 4200, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
    #expect(bottom.map(\.height).reduce(0, +) == 800)
  }

  @Test func emptyPageHasNoSlices() {
    #expect(planFrame(offsetPx: 0, viewHeightPx: 900, pageHeightPx: 0, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
  }

  @Test func emptyOrNegativeViewHasNoSlices() {
    #expect(planFrame(offsetPx: 0, viewHeightPx: 0, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
    #expect(planFrame(offsetPx: 100, viewHeightPx: -900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
  }

  @Test func nonPositiveTileOrCellHeightHasNoSlices() {
    #expect(planFrame(offsetPx: 0, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 0, cellHeightPx: 30, firstRow: 2).isEmpty)
    #expect(planFrame(offsetPx: 0, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 0, firstRow: 2).isEmpty)
  }

  @Test func offsetEntirelyPastEitherEndHasNoSlices() {
    #expect(planFrame(offsetPx: -900, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
    #expect(planFrame(offsetPx: -5000, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
    #expect(planFrame(offsetPx: 5000, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
    #expect(planFrame(offsetPx: 9000, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
  }

  @Test func shortLastTileStopsAtThePageEnd() {
    // Tile 9 covers 4608 ..< 5000, 392 px of a 512 px tile.
    #expect(planFrame(offsetPx: 4500, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
      == [Slice(tileIndex: 8, srcY: 404, height: 108, row: 2, offsetY: 0), Slice(tileIndex: 9, srcY: 0, height: 392, row: 5, offsetY: 18)])
  }

  @Test func extremeOffsetsDoNotTrap() {
    for offset in [Int.min, Int.min + 1, -1_000_000_000, Int.max - 900, Int.max - 1, Int.max] {
      #expect(planFrame(offsetPx: offset, viewHeightPx: 900, pageHeightPx: 500_000_000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
    }
    // Huge page and view heights near the end of Int.
    let nearEnd = planFrame(offsetPx: Int.max - 1000, viewHeightPx: 900, pageHeightPx: Int.max, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
    #expect(nearEnd.map(\.height).reduce(0, +) == 900)
    let lastRows = planFrame(offsetPx: Int.max - 100, viewHeightPx: 900, pageHeightPx: Int.max, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
    #expect(lastRows.map(\.height).reduce(0, +) == 100)
    let hugeView = planFrame(offsetPx: 0, viewHeightPx: Int.max, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
    #expect(hugeView.map(\.height).reduce(0, +) == 5000)
    let hugeViewAbove = planFrame(offsetPx: -6000, viewHeightPx: Int.max, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2)
    #expect(hugeViewAbove.map(\.height).reduce(0, +) == 5000)
    #expect(hugeViewAbove.first == Slice(tileIndex: 0, srcY: 0, height: 512, row: 202, offsetY: 0))
    #expect(planFrame(offsetPx: Int.min, viewHeightPx: Int.max, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2).isEmpty)
  }

  @Test func randomInputsKeepTheInvariants() {
    var rng = SplitMix64(seed: 0x5eed_7e11)
    for _ in 0..<500 {
      let page = rng.next(in: 0...20_000)
      let tile = rng.next(in: 0...3) == 0 ? 512 : rng.next(in: 1...1024)
      let cell = rng.next(in: 1...60)
      let view = rng.next(in: -100...3000)
      let offset = rng.next(in: -3500...(page + 3500))
      let firstRow = rng.next(in: 1...3)
      let slices = planFrame(offsetPx: offset, viewHeightPx: view, pageHeightPx: page, tileHeightPx: tile, cellHeightPx: cell, firstRow: firstRow)
      let context = "offset \(offset) view \(view) page \(page) tile \(tile) cell \(cell)"

      let visibleStart = max(offset, 0)
      let visibleEnd = min(offset + view, page)
      #expect(slices.map(\.height).reduce(0, +) == max(0, visibleEnd - visibleStart), "\(context)")

      var pageY = visibleStart
      for s in slices {
        #expect(s.height > 0, "\(context)")
        #expect(s.srcY >= 0 && s.srcY + s.height <= tile, "\(context)")
        #expect(s.offsetY >= 0 && s.offsetY < cell, "\(context)")
        #expect(s.row >= firstRow, "\(context)")
        // Contiguous on the page and in the view: each slice starts where the previous one ended.
        #expect(s.tileIndex * tile + s.srcY == pageY, "\(context)")
        #expect((s.row - firstRow) * cell + s.offsetY == pageY - offset, "\(context)")
        pageY += s.height
      }
    }
  }
}

/// A small seeded generator so the property test is the same on every run.
private struct SplitMix64 {
  private var state: UInt64
  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  mutating func next(in range: ClosedRange<Int>) -> Int {
    range.lowerBound + Int(next() % UInt64(range.upperBound - range.lowerBound + 1))
  }
}
