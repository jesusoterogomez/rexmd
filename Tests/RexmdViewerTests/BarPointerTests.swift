import RexmdRender
import RexmdScroll
import RexmdTerminal
@testable import RexmdViewer
import Testing

@Suite struct BarPointerTests {
  let layout = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)

  @Test func theToggleAndThePathAnswerOverTheBarsFullHeight() {
    let path = 24..<400
    #expect(barHover(x: Int(layout.rawSegment.midX), y: 0, layout: layout, pathExtent: path) == .segment(.raw))
    #expect(barHover(x: Int(layout.previewSegment.midX), y: layout.barHeightPx - 1, layout: layout, pathExtent: path)
      == .segment(.preview))
    #expect(barHover(x: 100, y: 2, layout: layout, pathExtent: path) == .path)
    #expect(barHover(x: 100, y: layout.barHeightPx - 1, layout: layout, pathExtent: path) == .path)
    // Past the path's text, below the bar, or with no path drawn: nothing.
    #expect(barHover(x: 600, y: 10, layout: layout, pathExtent: path) == nil)
    #expect(barHover(x: 100, y: layout.barHeightPx, layout: layout, pathExtent: path) == nil)
    #expect(barHover(x: 100, y: 10, layout: layout, pathExtent: nil) == nil)
  }

  @Test func theHandShowsOverWhatAClickActsOn() {
    func shape(
      page: Bool = true, bar: Bool = false, copy: Bool = false, drag: Bool = false, link: Bool = false,
      grabbable: Bool = false, grabbing: Bool = false
    ) -> TerminalModes.PointerShape {
      pointerShape(
        overPage: page, overBarControl: bar, overCopyButton: copy, dragging: drag, overLink: link,
        overGrabbable: grabbable, grabbing: grabbing)
    }
    #expect(shape(page: false, bar: true) == .pointer)
    #expect(shape(page: false) == .default)
    #expect(shape(link: true) == .pointer)
    #expect(shape() == .text)
    #expect(shape(copy: true) == .default)
    #expect(shape(drag: true, link: true) == .text)
    #expect(shape(page: false, bar: true, drag: true) == .default)
    // A wide diagram (or the diagram viewer's picture) can be grabbed; while it is held, the hand is closed wherever the
    // pointer goes.
    #expect(shape(grabbable: true) == .grab)
    #expect(shape(copy: true, grabbable: true) == .default)
    #expect(shape(drag: true, grabbable: true) == .text)
    #expect(shape(grabbable: true, grabbing: true) == .grabbing)
    #expect(shape(page: false, bar: true, grabbing: true) == .grabbing)
  }

  @Test func thePathLightsUpOnlyWhileCmdIsHeld() {
    #expect(barHoverDrawn(.path, commandHeld: false) == nil)
    #expect(barHoverDrawn(.path, commandHeld: true) == .path)
    #expect(barHoverDrawn(.segment(.raw), commandHeld: false) == .segment(.raw))
    #expect(barHoverDrawn(nil, commandHeld: true) == nil)
  }

  @Test func aNoteTakesPriorityOverTheKeyHint() {
    #expect(barNote(text: nil, hover: nil) == nil)
    #expect(barNote(text: nil, hover: .segment(.raw)) == .keyHint("R"))
    #expect(barNote(text: nil, hover: .path) == nil)
    #expect(barNote(text: "Copied", hover: .segment(.preview)) == .text("Copied"))
    #expect(barNote(text: "125 %", hover: nil) == .text("125 %"))
  }
}
