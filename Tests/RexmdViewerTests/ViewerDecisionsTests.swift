import CoreGraphics
import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct ViewerDecisionsTests {
  private let big = ViewerGeometry(pane: PaneSize(columns: 75, rows: 40, widthPx: 1200, heightPx: 1200), scale: 2)
  private let small = ViewerGeometry(pane: PaneSize(columns: 75, rows: 3, widthPx: 1200, heightPx: 90), scale: 2)

  @Test func tooSmallEnterAndLeave() {
    let enter = sizeChange(wasTooSmall: false, to: small)
    #expect(enter.placementsGone && enter.commands == tooSmallScreen(columns: 75))
    let stay = sizeChange(wasTooSmall: true, to: small)
    #expect(stay.placementsGone && stay.commands.contains("rexmd: pane too small"))
    let leave = sizeChange(wasTooSmall: true, to: big)
    #expect(leave == SizeChange(commands: "\u{1b}[2J", placementsGone: true))
    #expect(sizeChange(wasTooSmall: false, to: big) == SizeChange(commands: "", placementsGone: false))
  }

  @Test func pagesAreRebuiltOnlyForANewWidthOrScale() {
    let built = PageBuild(widthPx: 1200, scale: 2)
    #expect(built == PageBuild(widthPx: big.pane.widthPx, scale: 2))   // a height change alone keeps the pages
    #expect(built != PageBuild(widthPx: 1216, scale: 2))
    #expect(built != PageBuild(widthPx: 1200, scale: 1))
  }

  /// A frame that scrolls the view always makes its first missing tile, and more only within the limit; other frames
  /// make every tile they show however long that takes.
  @Test func aScrollingFrameStartsTilesOnlyWithinItsLimit() {
    #expect(startsTile(scrolls: true, madeOne: false, elapsed: 0.010, limit: 0.002))
    #expect(startsTile(scrolls: true, madeOne: true, elapsed: 0.0019, limit: 0.002))
    #expect(!startsTile(scrolls: true, madeOne: true, elapsed: 0.002, limit: 0.002))
    #expect(startsTile(scrolls: false, madeOne: true, elapsed: 0.010, limit: 0.002))
  }

  @Test func framesAreWrittenOnlyWhenTheyChange() {
    #expect(tickWork(frameChanged: true, hasPending: false, isAnimating: false) == .writeFrame)
    #expect(tickWork(frameChanged: false, hasPending: true, isAnimating: false) == .flushOnly)
    #expect(tickWork(frameChanged: false, hasPending: false, isAnimating: true) == .flushOnly)
    #expect(tickWork(frameChanged: false, hasPending: false, isAnimating: false) == .spareTime)
  }

  @Test func inputRunsAFrameOnlyWhenNoneRanThisPeriod() {
    #expect(!framesAfterInput(now: 1.005, lastFrameAt: 1.0))
    #expect(framesAfterInput(now: 1.008, lastFrameAt: 1.0))
  }

  private func cacheWithTiles() -> TileCache {
    var cache = TileCache(budgetBytes: 10_000, tileBytes: 100)
    for index in 0..<4 { _ = cache.insert(TileKey(page: 0, index: index), imageID: UInt32(100 + index), protected: [], at: 0) }
    _ = cache.insert(TileKey(page: 1, index: 0), imageID: 200, protected: [], at: 0)
    return cache
  }

  @Test func repliesAreRouted() {
    var cache = cacheWithTiles()
    #expect(routeReply(id: 101, ok: true, message: "OK", cache: &cache, chromeImageIDs: []) == .none)
    #expect(routeReply(id: 101, ok: false, message: "ENOENT: image not found", cache: &cache, chromeImageIDs: [])
      == .tileGone(TileKey(page: 0, index: 1)))
    #expect(cache.imageID(for: TileKey(page: 0, index: 1)) == nil)
    #expect(routeReply(id: 7, ok: false, message: "ENOENT: image not found", cache: &cache, chromeImageIDs: [7]) == .chromeGone(7))
    #expect(routeReply(id: 9, ok: false, message: "ENOENT: image not found", cache: &cache, chromeImageIDs: [7]) == .unknownGone)
    #expect(routeReply(id: 102, ok: false, message: "EINVAL: bad", cache: &cache, chromeImageIDs: [])
      == .error("graphics reply for image 102: EINVAL: bad"))
    #expect(cache.imageID(for: TileKey(page: 0, index: 2)) == 102)   // an error forgets nothing
  }

  @Test func invalidatedTilesOnScreenGoStaleOthersAreDropped() {
    var cache = cacheWithTiles()
    // Rows 600 ..< 1100 of page 0 cover tiles 1 and 2; tile 1 is on screen.
    let (stale, deleted) = invalidateTiles(
      covering: [CGRect(x: 0, y: 600, width: 100, height: 500)], pageIndex: 0, cache: &cache, placed: [101, 200])
    #expect(stale == [TileKey(page: 0, index: 1)])
    #expect(deleted == [102])
    #expect(cache.imageID(for: TileKey(page: 0, index: 1)) == 101)   // its pixels stay until it is made again
    #expect(cache.imageID(for: TileKey(page: 0, index: 2)) == nil)
    #expect(cache.imageID(for: TileKey(page: 1, index: 0)) == 200)   // the other page is untouched
  }

  @Test func aTileLostThreeTimesRunningRestsFor2sAndIsLoggedOnce() {
    var retry = TileRetry()
    let key = TileKey(page: 0, index: 3)
    let first = retry.failed(key, at: 0), second = retry.failed(key, at: 0.5)
    #expect(!first && !second && retry.mayMake(key, at: 0.6))
    let third = retry.failed(key, at: 1)
    #expect(third)
    #expect(!retry.mayMake(key, at: 2.9) && retry.mayMake(key, at: 3))
    #expect(retry.mayMake(TileKey(page: 0, index: 4), at: 1))
    // It fails three times again: it rests again, without another log line.
    let again = [retry.failed(key, at: 3.1), retry.failed(key, at: 3.2), retry.failed(key, at: 3.3)]
    #expect(again == [false, false, false] && !retry.mayMake(key, at: 4))
    // Failures more than 2 s apart are not consecutive.
    var spaced = TileRetry()
    let apart = [spaced.failed(key, at: 0), spaced.failed(key, at: 3), spaced.failed(key, at: 6)]
    #expect(apart == [false, false, false] && spaced.mayMake(key, at: 6.1))
  }
}
