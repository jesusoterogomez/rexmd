import CoreGraphics
import RexmdScroll
import Testing

@Suite struct DiagramViewerLayoutTests {
  /// A 1,600 x 1,080 px pane at scale 2 whose page area starts 60 px down.
  private let layout = DiagramViewerLayout(paneWidthPx: 1_600, paneHeightPx: 1_080, viewTopPx: 60, scale: 2)

  @Test func thePillSitsAtTheBottomRightAndTheCloseButtonAtTheTopRight() throws {
    let layout = try #require(layout)
    // 8 pt in from the right and bottom edges, 32 pt tall.
    #expect(layout.pill.maxX == 1_584 && layout.pill.maxY == 1_064 && layout.pill.height == 64)
    #expect(layout.closeButton == CGRect(x: 1_520, y: 76, width: 64, height: 64))
    // Left to right: −, the zoom, +, the fit button.
    #expect(layout.zoomOutButton.maxX == layout.label.minX && layout.label.maxX == layout.zoomInButton.minX)
    #expect(layout.fitButton.minX > layout.zoomInButton.maxX && layout.fitButton.maxX < layout.pill.maxX)
    #expect(layout.dividerX > layout.zoomInButton.maxX && layout.dividerX < layout.fitButton.minX)
  }

  @Test func eachControlIsFoundUnderThePointer() throws {
    let layout = try #require(layout)
    func target(_ box: CGRect) -> DiagramViewerTarget? { layout.target(atX: Int(box.midX), y: Int(box.midY)) }
    #expect(target(layout.zoomOutButton) == .zoomOut && target(layout.zoomInButton) == .zoomIn)
    #expect(target(layout.fitButton) == .fit && target(layout.closeButton) == .close)
    #expect(target(layout.label) == .label && !DiagramViewerTarget.label.isButton && DiagramViewerTarget.fit.isButton)
    #expect(layout.target(atX: 800, y: 500) == nil)
  }

  @Test func aPaneWithNoRoomForTheControlsHasNone() {
    #expect(DiagramViewerLayout(paneWidthPx: 200, paneHeightPx: 1_080, viewTopPx: 60, scale: 2) == nil)
    #expect(DiagramViewerLayout(paneWidthPx: 1_600, paneHeightPx: 200, viewTopPx: 60, scale: 2) == nil)
  }
}
