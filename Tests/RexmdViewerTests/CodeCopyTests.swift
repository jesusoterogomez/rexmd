import RexmdLayout
import RexmdScroll
import RexmdTerminal
@testable import RexmdViewer
import Testing

@Suite struct CodeCopyViewerTests {
  @Test func theButtonIsNormalUntilThePointerIsOnIt() {
    #expect(codeCopyState(isOverButton: false, copiedAt: nil, now: 10) == .normal)
    #expect(codeCopyState(isOverButton: true, copiedAt: nil, now: 10) == .hover)
  }

  @Test func aCopiedButtonShowsCopiedForOneAndAHalfSecondsThenReturns() {
    #expect(codeCopyState(isOverButton: true, copiedAt: 10, now: 10) == .copied)
    #expect(codeCopyState(isOverButton: false, copiedAt: 10, now: 11.4) == .copied)
    #expect(codeCopyState(isOverButton: true, copiedAt: 10, now: 11.5) == .hover)
    #expect(codeCopyState(isOverButton: false, copiedAt: 10, now: 12) == .normal)
  }

  @Test func theSpecDoesNotChangeWhenTheButtonMoves() {
    // Only the state, the theme and the scale are in the spec: a scroll that moves the button re-renders nothing.
    let a = CodeCopySpec(state: .normal, theme: .fallbackDark, scale: 2)
    #expect(a == CodeCopySpec(state: .normal, theme: .fallbackDark, scale: 2))
    #expect(a != CodeCopySpec(state: .hover, theme: .fallbackDark, scale: 2))
    #expect(a != CodeCopySpec(state: .normal, theme: .fallbackLight, scale: 2))
    #expect(a != CodeCopySpec(state: .normal, theme: .fallbackDark, scale: 1))
    var slot = ChromeSlot<CodeCopySpec>()
    var next: UInt32 = 0
    #expect(slot.show(a) { next += 1; return next }.upload == 1)
    #expect(slot.show(a) { next += 1; return next } == (nil, nil))
    #expect(slot.show(nil) { next += 1; return next }.delete == 1)
  }

  @Test func theButtonIsPlacedOverTheTilesAndUnderTheFindPanel() {
    let input = FrameInput(
      slices: [], tileImage: { _ in 0 }, previouslyPlaced: [], bar: 1, progress: 2, progressWidthPx: 0, paneWidthPx: 1200,
      thumb: nil, thumbRow: 0, thumbOffsetY: 0, thumbX: 0, lastRow: 59, cellWidthPx: 16, cellHeightPx: 30,
      barHeightPx: 54, codeCopy: 77, codeCopyWidthPx: 44, codeCopyHeightPx: 44, codeCopyX: 1000, codeCopyY: 215)
    let (out, _) = encodeFrame(input)
    // Row 8 starts at y 210, column 63 at x 992.
    #expect(
      out.contains(
        Kitty.place(
          id: 77, placement: 5, row: 8, column: 63, srcX: 0, srcY: 0, srcW: 44, srcH: 44, offsetX: 8, offsetY: 5, z: 2)))
    var without = input
    without.codeCopy = nil
    #expect(!encodeFrame(without).output.contains("i=77"))
  }
}
