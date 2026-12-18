import CoreGraphics
import RexmdScroll
import Testing

@Suite struct CodeCopyButtonTests {
  /// A box in a pane at scale 2: x 100 ..< 1100, y 400 ..< 700, in a page area from y 100 to y 1000.
  let box = CGRect(x: 100, y: 400, width: 1000, height: 300)

  private func rect(_ box: CGRect? = nil, top: Double = 100, bottom: Double = 1000) -> CGRect? {
    CodeCopyButton.rect(box: box ?? self.box, viewTopPx: top, viewBottomPx: bottom, scale: 2)
  }

  @Test func theButtonIsInsideTheTopRightOfTheBoxByTheInset() throws {
    let r = try #require(rect())
    #expect(r.width == 44 && r.height == 44)
    #expect(r.maxX == box.maxX - 12)
    #expect(r.minY == box.minY + 12)
  }

  @Test func theBoxsSidewaysScrollDoesNotMoveItBecauseTheBoxDoesNotMove() throws {
    // The box is the same rect however far its code is scrolled; so is the button.
    #expect(try #require(rect()) == #require(rect(box)))
  }

  @Test func aBoxWhoseTopIsAboveThePageAreaGetsTheButtonAtTheTopOfWhatShows() throws {
    let scrolled = CGRect(x: 100, y: 40, width: 1000, height: 300)
    let r = try #require(rect(scrolled))
    let areaTop: CGFloat = 100
    #expect(r.minY == areaTop + 12)
    #expect(r.maxX == scrolled.maxX - 12)
  }

  @Test func aBoxWhoseBottomIsBelowThePageAreaKeepsTheButtonAtItsTop() throws {
    let r = try #require(rect(CGRect(x: 100, y: 900, width: 1000, height: 400)))
    #expect(r.minY == 912)
  }

  @Test func aBarelyShowingBoxHoldsTheButtonWithinWhatShows() throws {
    // 50 px of the box show: the button's 44 px fit, with less than the inset above them.
    let barely = CGRect(x: 100, y: 50, width: 1000, height: 100)
    let r = try #require(rect(barely))
    #expect(r.minY >= 100 && r.maxY <= 150)
    // Less than a button's height shows: none.
    #expect(rect(CGRect(x: 100, y: 70, width: 1000, height: 60)) == nil)
    #expect(rect(CGRect(x: 100, y: 990, width: 1000, height: 300)) == nil)
  }

  @Test func aBoxTooNarrowForTheButtonHasNone() {
    #expect(rect(CGRect(x: 100, y: 400, width: 40, height: 300)) == nil)
  }

  @Test func theSizeAndInsetFollowTheScale() {
    #expect(CodeCopyButton.sizePx(scale: 1) == 22 && CodeCopyButton.sizePx(scale: 2) == 44)
    #expect(CodeCopyButton.insetPx(scale: 1) == 6 && CodeCopyButton.insetPx(scale: 2) == 12)
  }
}
