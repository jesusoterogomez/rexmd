import RexmdRender
import RexmdScroll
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

  @Test func aNoteTakesPriorityOverTheKeyHint() {
    #expect(barNote(text: nil, hover: nil) == nil)
    #expect(barNote(text: nil, hover: .segment(.raw)) == .keyHint("R"))
    #expect(barNote(text: nil, hover: .path) == nil)
    #expect(barNote(text: "Copied", hover: .segment(.preview)) == .text("Copied"))
    #expect(barNote(text: "125 %", hover: nil) == .text("125 %"))
  }
}
