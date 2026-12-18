import RexmdViewer
import Testing

@Suite struct TileCacheTests {
  private func key(_ index: Int, page: Int = 0) -> TileKey { TileKey(page: page, index: index) }

  @Test func evictsLeastRecentlyUsedButNeverProtected() {
    var c = TileCache(budgetBytes: 300, tileBytes: 100)
    #expect(c.insert(TileKey(page: 0, index: 0), imageID: 10, protected: [], at: 1) == [])
    #expect(c.insert(TileKey(page: 0, index: 1), imageID: 11, protected: [], at: 2) == [])
    #expect(c.insert(TileKey(page: 0, index: 2), imageID: 12, protected: [], at: 3) == [])
    c.touch(TileKey(page: 0, index: 0), at: 4)
    #expect(c.insert(TileKey(page: 0, index: 3), imageID: 13, protected: [TileKey(page: 0, index: 1)], at: 5) == [12])
    #expect(c.imageID(for: TileKey(page: 0, index: 2)) == nil)
    #expect(c.count == 3)
  }

  @Test func forgetReturnsTheKey() {
    var c = TileCache(budgetBytes: 300, tileBytes: 100)
    _ = c.insert(TileKey(page: 1, index: 4), imageID: 77, protected: [], at: 1)
    #expect(c.forget(imageID: 77) == TileKey(page: 1, index: 4))
    #expect(c.forget(imageID: 77) == nil)
  }

  @Test func reinsertingAKeyReturnsTheOldImageAndCountsItOnce() {
    var c = TileCache(budgetBytes: 200, tileBytes: 100)
    _ = c.insert(key(0), imageID: 10, protected: [], at: 1)
    _ = c.insert(key(1), imageID: 11, protected: [], at: 2)
    #expect(c.insert(key(0), imageID: 20, protected: [], at: 3) == [10])
    #expect(c.count == 2)
    #expect(c.imageID(for: key(0)) == 20)
    #expect(c.forget(imageID: 10) == nil)
    // Re-inserting also refreshed key 0, so key 1 is now the least recently used.
    #expect(c.insert(key(2), imageID: 12, protected: [], at: 4) == [11])
  }

  @Test func reinsertingTheSameImageDeletesNothing() {
    var c = TileCache(budgetBytes: 200, tileBytes: 100)
    _ = c.insert(key(0), imageID: 10, protected: [], at: 1)
    #expect(c.insert(key(0), imageID: 10, protected: [], at: 2) == [])
    #expect(c.count == 1)
    #expect(c.imageID(for: key(0)) == 10)
  }

  @Test func reusedImageIDMovesToTheNewKey() {
    var c = TileCache(budgetBytes: 300, tileBytes: 100)
    _ = c.insert(key(0), imageID: 10, protected: [], at: 1)
    #expect(c.insert(key(1), imageID: 10, protected: [], at: 2) == [])
    #expect(c.imageID(for: key(0)) == nil)
    #expect(c.count == 1)
    #expect(c.forget(imageID: 10) == key(1))
  }

  @Test func budgetSmallerThanOneTileKeepsTheTileJustInserted() {
    var c = TileCache(budgetBytes: 50, tileBytes: 100)
    #expect(c.insert(key(0), imageID: 10, protected: [], at: 1) == [])
    #expect(c.count == 1)
    #expect(c.insert(key(1), imageID: 11, protected: [], at: 2) == [10])
    #expect(c.imageID(for: key(1)) == 11)
    #expect(c.count == 1)
  }

  @Test func evictsNothingWhenEverythingElseIsProtected() {
    var c = TileCache(budgetBytes: 200, tileBytes: 100)
    _ = c.insert(key(0), imageID: 10, protected: [], at: 1)
    _ = c.insert(key(1), imageID: 11, protected: [], at: 2)
    #expect(c.insert(key(2), imageID: 12, protected: [key(0), key(1)], at: 3) == [])
    #expect(c.count == 3)
    // Once they stop being protected, the cache comes back within budget, oldest first.
    #expect(c.insert(key(3), imageID: 13, protected: [], at: 4) == [10, 11])
    #expect(c.count == 2)
  }

  @Test func touchOnAnUnknownKeyIsANoOp() {
    var c = TileCache(budgetBytes: 200, tileBytes: 100)
    c.touch(key(9), at: 1)
    #expect(c.count == 0)
    #expect(c.imageID(for: key(9)) == nil)
    _ = c.insert(key(0), imageID: 10, protected: [], at: 2)
    c.touch(key(9), at: 3)
    #expect(c.count == 1)
  }

  @Test func equalTimesEvictTheEarlierCallFirst() {
    var c = TileCache(budgetBytes: 200, tileBytes: 100)
    _ = c.insert(key(0), imageID: 10, protected: [], at: 1)
    _ = c.insert(key(1), imageID: 11, protected: [], at: 1)
    #expect(c.insert(key(2), imageID: 12, protected: [], at: 1) == [10])
    c.touch(key(1), at: 1)  // Now after key 2 among the tiles stamped 1.
    #expect(c.insert(key(3), imageID: 13, protected: [], at: 1) == [12])
  }

  @Test func evictionFollowsTimeNotCallOrder() {
    var c = TileCache(budgetBytes: 200, tileBytes: 100)
    _ = c.insert(key(0), imageID: 10, protected: [], at: 5)
    _ = c.insert(key(1), imageID: 11, protected: [], at: 2)
    #expect(c.insert(key(2), imageID: 12, protected: [], at: 6) == [11])
  }

  @Test func removeAllReturnsEveryImage() {
    var c = TileCache(budgetBytes: 1000, tileBytes: 100)
    for i in 0..<5 { _ = c.insert(key(i), imageID: UInt32(10 + i), protected: [], at: Double(i)) }
    #expect(Set(c.removeAll()) == [10, 11, 12, 13, 14])
    #expect(c.count == 0)
    #expect(c.imageID(for: key(0)) == nil)
    #expect(c.forget(imageID: 10) == nil)
    #expect(c.removeAll() == [])
    // Still usable afterwards.
    #expect(c.insert(key(0), imageID: 30, protected: [], at: 10) == [])
    #expect(c.count == 1)
  }

  @Test func manyTilesStayWithinBudgetAndConsistent() {
    // A narrow pane: hundreds of tiles in budget, thousands inserted while scrolling down and back up.
    var c = TileCache(budgetBytes: 300 * 100, tileBytes: 100)
    var live = Set<UInt32>()
    var nextID: UInt32 = 1
    var time = 0.0
    for index in Array(0..<2000) + Array((0..<2000).reversed()) {
      time += 1
      let k = key(index)
      if c.imageID(for: k) != nil {
        c.touch(k, at: time)
        continue
      }
      let protected: Set<TileKey> = [key(index - 1), key(index + 1)]
      let deleted = c.insert(k, imageID: nextID, protected: protected, at: time)
      live.insert(nextID)
      nextID += 1
      for id in deleted { #expect(live.remove(id) != nil) }
      #expect(c.count <= 300)
    }
    #expect(c.count == live.count)
    #expect(Set(c.removeAll()) == live)
  }

  /// A pane 4560 px wide: tiles of the whole width (9.3 MB) fit the 64 MB budget only 6 times, fewer than a 2624 px view
  /// shows (up to 7) with a tile ready each way, so preparing one evicted the other, frame after frame. The capacity
  /// never drops below the view's tiles, one ahead each way and two to spare.
  @Test func capacityNeverDropsBelowTheViewAndATileAheadEachWay() {
    #expect(
      tileCacheCapacity(budgetBytes: 64_000_000, tileBytes: 4560 * 512 * 4, viewHeightPx: 2624, tileHeightPx: 512)
        == 11)
    #expect(
      tileCacheCapacity(budgetBytes: 64_000_000, tileBytes: 1632 * 512 * 4, viewHeightPx: 2624, tileHeightPx: 512)
        == 19)
    // A tile of no bytes never fills the budget; a view of no tiles needs none.
    #expect(tileCacheCapacity(budgetBytes: 300, tileBytes: 0, viewHeightPx: 0, tileHeightPx: 0) == Int.max)
    #expect(tileCacheCapacity(budgetBytes: 300, tileBytes: 100, viewHeightPx: 1000, tileHeightPx: 0) == 3)
  }

  @Test func aLowerCapacityEvictsAtTheNextInsert() {
    var c = TileCache(budgetBytes: 400, tileBytes: 100)
    for i in 0..<4 { _ = c.insert(key(i), imageID: UInt32(10 + i), protected: [], at: Double(i)) }
    c.capacity = 2
    #expect(c.count == 4)
    #expect(c.insert(key(4), imageID: 14, protected: [key(3)], at: 5) == [10, 11, 12])
    #expect(c.count == 2)
  }

  /// With room for the view and one tile ahead each way, preparing both neighbours, each protecting the view and both
  /// neighbours, evicts none of them.
  @Test func preparingBothNeighboursEvictsNeitherOnceTheyFit() {
    var c = TileCache(budgetBytes: 0, tileBytes: 1)
    c.capacity = tileCacheCapacity(budgetBytes: 0, tileBytes: 1, viewHeightPx: 2624, tileHeightPx: 512)
    let visible = Set((3..<10).map { key($0) })
    var time = 0.0
    for k in visible.sorted(by: { $0.index < $1.index }) {
      time += 1
      _ = c.insert(k, imageID: UInt32(100 + k.index), protected: visible, at: time)
    }
    let kept = visible.union([key(2), key(10)])
    for _ in 0..<3 {
      for k in [key(10), key(2)] where c.imageID(for: k) == nil {
        time += 1
        #expect(c.insert(k, imageID: UInt32(100 + k.index), protected: kept, at: time) == [])
      }
    }
    #expect(c.count == 9)
  }
}
