import RexmdViewer
import Testing

@Suite struct PendingPlaceTests {
  private let deep = SourceAnchor(line: 38_585, fraction: 0)

  @Test func relativeScrollingWhilePendingIsAddedToThePlace() {
    var place = ReaderPlace()
    // Put at the estimate, offset 1,000,000; the place turns out to be at 1,105,000 once laid out.
    place.placed(deep, pending: true, estimateOffset: 1_000_000)
    place.scrolledRelatively()   // `j`: 90 px down from the estimate
    #expect(place.isPending && place.wanted == deep)
    #expect(place.settle(placeY: 1_105_000, viewOffset: 1_000_090) == 1_105_090)
    // The reader scrolled, so from now on the view is their place.
    #expect(!place.isPending && place.wanted == nil)
  }

  @Test func withoutScrollingThePlaceIsKeptExactly() {
    var place = ReaderPlace()
    place.placed(deep, pending: true, estimateOffset: 1_000_000)
    #expect(place.settle(placeY: 1_105_000, viewOffset: 1_000_000) == 1_105_000)
    #expect(!place.isPending && place.wanted == deep)
  }

  @Test func absoluteMovesAndScrollsOnAReachedPlaceForgetIt() {
    var pending = ReaderPlace()
    pending.placed(deep, pending: true, estimateOffset: 1_000_000)
    pending.forget()   // `g`, `G`, a thumb drag or a track click
    #expect(pending.wanted == nil && !pending.isPending && pending.estimateOffset == nil)

    var exact = ReaderPlace()
    exact.placed(deep, pending: false, estimateOffset: 5)
    #expect(exact.estimateOffset == nil)
    exact.scrolledRelatively()   // a scroll from an exact place: the view is the place now
    #expect(exact.wanted == nil)
  }
}
