import Foundation
import RexmdViewer
import Testing

@Suite struct SelectionModelTests {
  @Test func clicksCountUpToATripleThenStartAgain() {
    var clicks = ClickCounter()
    #expect(clicks.press(x: 100, y: 100, at: 0) == 1)
    #expect(clicks.press(x: 102, y: 101, at: 0.2) == 2)
    #expect(clicks.press(x: 101, y: 100, at: 0.4) == 3)
    #expect(clicks.press(x: 101, y: 100, at: 0.5) == 1)
    // Too late, or too far, starts a new run.
    #expect(clicks.press(x: 101, y: 100, at: 2) == 1)
    #expect(clicks.press(x: 140, y: 100, at: 2.1) == 1)
  }

  @Test func aDragSelectsFromTheEarlierEndToTheLater() {
    let word = NSRange(location: 10, length: 5)
    var drag = SelectionDrag(anchor: word, head: word)
    #expect(drag.range == word)
    drag.head = NSRange(location: 30, length: 4)
    #expect(drag.range == NSRange(location: 10, length: 24))
    // Backwards: the pressed word stays selected.
    drag.head = NSRange(location: 2, length: 3)
    #expect(drag.range == NSRange(location: 2, length: 13))
    // A plain click selects nothing.
    let click = NSRange(location: 7, length: 0)
    #expect(SelectionDrag(anchor: click, head: click).range == nil)
    #expect(SelectionDrag(anchor: click, head: NSRange(location: 3, length: 0)).range == NSRange(location: 3, length: 4))
  }

  @Test func autoscrollMovesOnlyOutsideThePageArea() {
    #expect(autoscrollStep(pointerY: 50, viewTop: 30, viewBottom: 600) == 0)
    #expect(autoscrollStep(pointerY: 0, viewTop: 30, viewBottom: 600) == -15)
    #expect(autoscrollStep(pointerY: 29, viewTop: 30, viewBottom: 600) == -4)
    #expect(autoscrollStep(pointerY: 600, viewTop: 30, viewBottom: 600) == 4)
    #expect(autoscrollStep(pointerY: 5000, viewTop: 30, viewBottom: 600) == 160)
  }

  @Test func sourceTextTakesWholeLinesWhateverTheEndings() {
    let source = "one\ntwo\r\nthree\rfour"
    #expect(sourceText(lines: 2...3, of: source) == "two\nthree")
    #expect(sourceText(lines: 4...9, of: source) == "four")
    #expect(sourceText(lines: 1...1, of: source) == "one")
    #expect(sourceText(lines: 2...2, of: "a\n\nb") == "")
  }
}
