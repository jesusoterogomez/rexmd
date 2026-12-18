import RexmdScroll
import Testing

@Suite struct SidewaysDragTests {
  @Test func withinTheSlopNothingMovesAndItIsStillAClick() {
    var drag = SidewaysDrag(x: 100, y: 200, offsetPx: 300, slopPx: 6, at: 0)
    #expect(drag.move(x: 104, y: 205, at: 0.01) == nil)
    #expect(!drag.isDragging)
    #expect(drag.releaseVelocity(at: 0.02) == 0)
  }

  @Test func pastTheSlopTheBlockFollowsThePointerOneToOneSideways() {
    var drag = SidewaysDrag(x: 100, y: 200, offsetPx: 300, slopPx: 6, at: 0)
    // The pointer moving right pulls the content right: less of its right side shows.
    #expect(drag.move(x: 110, y: 200, at: 0.01) == 290)
    #expect(drag.isDragging)
    #expect(drag.move(x: 40, y: 200, at: 0.02) == 360)
    // Once dragging, it stays a drag even back inside the slop.
    #expect(drag.move(x: 101, y: 200, at: 0.03) == 299)
  }

  @Test func verticalMotionNeitherStartsNorMovesTheDrag() {
    var drag = SidewaysDrag(x: 100, y: 200, offsetPx: 300, slopPx: 6, at: 0)
    // A vertical move past the slop makes it a drag (no click), but the block does not move.
    #expect(drag.move(x: 100, y: 260, at: 0.01) == 300)
    #expect(drag.isDragging)
    #expect(drag.move(x: 80, y: 120, at: 0.02) == 320)
  }

  @Test func aReleaseRightAfterAQuickMoveFlingsAtTheMovesSpeed() {
    var drag = SidewaysDrag(x: 500, y: 200, offsetPx: 0, slopPx: 6, at: 0)
    // 20 px left every 10 ms: 2,000 px/s, showing more of the right side.
    for i in 1...10 { _ = drag.move(x: 500 - 20 * i, y: 200, at: 0.01 * Double(i)) }
    let velocity = drag.releaseVelocity(at: 0.105)
    #expect(abs(velocity - 2_000) < 1)
  }

  @Test func aReleaseAfterThePointerStoppedDoesNotFling() {
    var drag = SidewaysDrag(x: 500, y: 200, offsetPx: 0, slopPx: 6, at: 0)
    for i in 1...10 { _ = drag.move(x: 500 - 20 * i, y: 200, at: 0.01 * Double(i)) }
    #expect(drag.releaseVelocity(at: 0.3) == 0)
  }

  @Test func aFlingCoastsAWhileSlowingDownAndStops() {
    var fling = SidewaysFling(velocityPx: 2_000, at: 0)
    var t = 0.0, total = 0.0, last = Double.infinity
    while !fling.isDone {
      t += 0.008
      let step = fling.step(to: t)
      #expect(step > 0 && step <= last)
      last = step
      total += step
      #expect(t < 3, "it comes to rest")
      if t >= 3 { break }
    }
    // About velocity times the decay time: it coasts, but not far.
    #expect(total > 400 && total < 900)
  }

  @Test func aSlowReleaseDoesNotFling() {
    #expect(SidewaysFling(velocityPx: 20, at: 0).isDone)
    var back = SidewaysFling(velocityPx: -2_000, at: 0)
    #expect(back.step(to: 0.008) < 0)
  }
}
