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
}
