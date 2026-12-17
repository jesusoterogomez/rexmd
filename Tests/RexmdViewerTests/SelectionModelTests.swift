import Foundation
import RexmdLayout
import RexmdTerminal
@testable import RexmdViewer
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
    #expect(drag.ends == (anchor: 10, focus: 34))
    // Backwards: the pressed word stays selected, and the focus is the pointer's side.
    drag.head = NSRange(location: 2, length: 3)
    #expect(drag.range == NSRange(location: 2, length: 13))
    #expect(drag.ends == (anchor: 15, focus: 2))
    // A plain click selects nothing.
    let click = NSRange(location: 7, length: 0)
    #expect(SelectionDrag(anchor: click, head: click).range == nil)
    #expect(SelectionDrag(anchor: click, head: NSRange(location: 3, length: 0)).range == NSRange(location: 3, length: 4))
    #expect(selectionRange(anchor: 9, focus: 4) == NSRange(location: 4, length: 5))
    #expect(selectionRange(anchor: 4, focus: 4) == nil)
  }

  @Test func shiftedArrowsCmdAAndCmdCAreSelectionKeys() {
    func arrow(_ a: Arrow, option: Bool = false, command: Bool = false, shift: Bool = true) -> SelectionKeyCommand? {
      selectionKeyCommand(.modifiedArrow(a, shift: shift, option: option, command: command))
    }
    #expect(arrow(.left) == .extend(.characterBackward) && arrow(.right) == .extend(.characterForward))
    #expect(arrow(.up) == .extend(.lineUp) && arrow(.down) == .extend(.lineDown))
    #expect(arrow(.left, option: true) == .extend(.wordBackward) && arrow(.right, option: true) == .extend(.wordForward))
    #expect(arrow(.up, option: true) == .extend(.paragraphStart) && arrow(.down, option: true) == .extend(.paragraphEnd))
    #expect(arrow(.left, command: true) == .extend(.lineStart) && arrow(.right, command: true) == .extend(.lineEnd))
    #expect(arrow(.up, command: true) == .extend(.documentStart) && arrow(.down, command: true) == .extend(.documentEnd))
    #expect(arrow(.left, command: true, shift: false) == nil)
    #expect(selectionKeyCommand(.command("a")) == .selectAll)
    #expect(selectionKeyCommand(.command("c")) == .copy)
    #expect(selectionKeyCommand(.escape) == .clear)
    // Plain keys scroll as before; y no longer copies.
    for key: Key in [.up, .down, .left, .right, .char("j"), .char("G"), .char(" "), .char("y"), .char("Y")] {
      #expect(selectionKeyCommand(key) == nil)
    }
  }

  @Test func theViewScrollsOnlyToBringTheFocusLineIntoView() {
    #expect(offsetRevealing(top: 100, bottom: 130, offset: 0, viewHeight: 600, margin: 30) == nil)
    #expect(offsetRevealing(top: 700, bottom: 730, offset: 0, viewHeight: 600, margin: 30) == 160)
    #expect(offsetRevealing(top: 50, bottom: 80, offset: 200, viewHeight: 600, margin: 30) == 20)
    #expect(offsetRevealing(top: 10, bottom: 40, offset: 200, viewHeight: 600, margin: 30) == 0)
  }

  @Test func theBarSaysCopiedForASecondAndAHalf() {
    #expect(barNote(isCopying: false, note: nil, notedAt: nil, now: 5) == nil)
    #expect(barNote(isCopying: true, note: nil, notedAt: nil, now: 5) == "Copying…")
    #expect(barNote(isCopying: false, note: "Copied", notedAt: 5, now: 5) == "Copied")
    #expect(barNote(isCopying: false, note: "Copied", notedAt: 5, now: 6.49) == "Copied")
    #expect(barNote(isCopying: false, note: "Copied", notedAt: 5, now: 6.5) == nil)
    // A second copy, or a zoom, restarts it.
    #expect(barNote(isCopying: false, note: "125 %", notedAt: 6.4, now: 7.5) == "125 %")
  }

  @Test func autoscrollStartsWithinALineOfTheEdgeAndSpeedsUpFurtherOut() {
    func step(_ y: Int) -> Double { autoscrollStep(pointerY: y, viewTop: 30, viewBottom: 600, margin: 30) }
    // Inside, clear of the margins: no scrolling.
    #expect(step(60) == 0 && step(300) == 0 && step(569) == 0)
    // Within a line of the edge, as the last report before the pointer leaves the pane may be.
    #expect(step(59) < 0 && step(570) > 0)
    #expect(abs(step(59)) < 3 && step(570) < 3)
    // Beyond the edge, faster the further out, up to the cap.
    #expect(step(0) < step(30) && step(30) < step(59))
    #expect(step(700) > step(600) && step(600) > step(570))
    #expect(step(5000) == 160)
  }

  @Test func changedRowsAreMergedBeforeRedrawing() {
    #expect(TilePainter.merged([10..<20, 0..<5, 18..<30, 30..<31, 40..<40]) == [0..<5, 10..<31])
  }
}
