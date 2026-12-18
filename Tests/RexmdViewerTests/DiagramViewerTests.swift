import CoreGraphics
import RexmdLayout
import RexmdScroll
import RexmdTerminal
@testable import RexmdViewer
import Testing

@Suite struct DiagramViewerTests {
  // MARK: Keys

  @Test func escapeClosesAndTheZoomKeysZoomTheDiagram() {
    #expect(diagramViewerKey(.escape) == .close)
    #expect(diagramViewerKey(.command("=")) == .zoomIn && diagramViewerKey(.command("+")) == .zoomIn)
    #expect(diagramViewerKey(.command("-")) == .zoomOut)
    #expect(diagramViewerKey(.command("0")) == .fit)
  }

  @Test func rClosesThenSwitchesAndQuittingStillQuits() {
    #expect(diagramViewerKey(.char("r")) == .closeAndToggleMode)
    #expect(diagramViewerKey(.control("c")) == .quit)
  }

  @Test func keysThatMoveThePageMeanNothingWhileItIsOpenSoThePageStaysWhereItWas() {
    // The page behind is not scrolled, searched or selected in: closing finds it where it was.
    let keys: [Key] = [
      .char("j"), .char("k"), .char(" "), .char("b"), .char("g"), .char("G"), .down, .up, .pageDown, .pageUp, .home,
      .end, .command("f"), .command("a"), .command("c"), .enter,
    ]
    for key in keys { #expect(diagramViewerKey(key) == nil, "\(key)") }
  }

  // MARK: Clicking a diagram

  @Test func aPressAndReleaseOnTheSameDiagramIsAClickAndADragIsNot() {
    let press = DiagramPress(block: 3, x: 400, y: 300)
    #expect(isDiagramClick(press: press, releaseX: 402, releaseY: 299, releasedOn: 3, slopPx: 6))
    // A drag: it selects instead.
    #expect(!isDiagramClick(press: press, releaseX: 480, releaseY: 300, releasedOn: 3, slopPx: 6))
    // Released over another block, or off any diagram.
    #expect(!isDiagramClick(press: press, releaseX: 400, releaseY: 300, releasedOn: 4, slopPx: 6))
    #expect(!isDiagramClick(press: press, releaseX: 400, releaseY: 300, releasedOn: nil, slopPx: 6))
    #expect(!isDiagramClick(press: nil, releaseX: 400, releaseY: 300, releasedOn: 3, slopPx: 6))
  }

  // MARK: The button and the frame

  @Test func aDiagramsButtonHasTheExpandIconAndRendersApartFromTheCopyButton() {
    let copy = CodeCopySpec(state: .normal, theme: .fallbackDark, scale: 2)
    let expand = CodeCopySpec(state: .normal, icon: .expand, theme: .fallbackDark, scale: 2)
    #expect(copy.icon == .copy && copy != expand)
  }

  @Test func theExpandButtonSitsAtTheVisibleTopRightOfAWideDiagramsColumn() throws {
    // A wide diagram's box is the column it shows in, whatever its sideways offset.
    let box = CGRect(x: 96, y: 400, width: 1_008, height: 600)
    let rect = try #require(CodeCopyButton.rect(box: box, viewTopPx: 60, viewBottomPx: 1_080, scale: 2))
    #expect(rect.maxX == box.maxX - 12 && rect.minY == box.minY + 12)
  }

  @Test func theViewerCoversThePageAreaAndPlacesItsPictureAndControlsOverIt() {
    let picture = FrameImage(id: 90, sourceX: 952, sourceY: 0, widthPx: 1_600, heightPx: 600, x: 0, y: 260)
    let pill = FrameImage(id: 91, widthPx: 308, heightPx: 64, x: 1_276, y: 1_000)
    let close = FrameImage(id: 92, widthPx: 64, heightPx: 64, x: 1_520, y: 76)
    let input = FrameInput(
      slices: [], tileImage: { _ in 0 }, previouslyPlaced: [7, 8], bar: 1, progress: 2, progressWidthPx: 0,
      paneWidthPx: 1_600, thumb: nil, thumbRow: 0, thumbOffsetY: 0, thumbX: 0, lastRow: 36, cellWidthPx: 16,
      cellHeightPx: 30, barHeightPx: 60, backdrop: 5, backdropRow: 3, backdropOffsetY: 0, backdropHeightPx: 1_020,
      diagram: picture, diagramControls: pill, diagramClose: close)
    let (out, placed) = encodeFrame(input)
    // No tile: the page's tiles lose their placements, and the backdrop covers the page area.
    #expect(placed.isEmpty)
    #expect(out.contains("a=d,d=i,i=7,p=1") && out.contains("a=d,d=i,i=8,p=1"))
    #expect(out.contains("a=p,i=5,p=1,x=0,y=0,w=1600,h=1020,X=0,Y=0,z=0"))
    // Row 9 starts at y 240, so 260 is 20 px into it.
    #expect(out.contains("\u{1b}[9;1H\u{1b}_Ga=p,i=90,p=1,x=952,y=0,w=1600,h=600,X=0,Y=20,z=1"))
    // Column 80 starts at x 1264; row 34 at y 990.
    #expect(out.contains("\u{1b}[34;80H\u{1b}_Ga=p,i=91,p=1,x=0,y=0,w=308,h=64,X=12,Y=10,z=3"))
    #expect(out.contains("\u{1b}[3;96H\u{1b}_Ga=p,i=92,p=1,x=0,y=0,w=64,h=64,X=0,Y=16,z=3"))
  }

  @Test func theControlsAreRenderedAgainOnlyWhenWhatTheyShowChanges() throws {
    let layout = try #require(DiagramViewerLayout(paneWidthPx: 1_600, paneHeightPx: 1_080, viewTopPx: 60, scale: 2))
    let a = DiagramControlsSpec(layout: layout, zoomLabel: "100 %", hover: nil, theme: .fallbackDark, scale: 2)
    var b = a
    #expect(a == b)
    b.zoomLabel = "125 %"
    #expect(a != b)
    b = a
    b.hover = .zoomIn
    #expect(a != b)
  }
}
