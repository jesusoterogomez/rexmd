import RexmdScroll
import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct ViewerInputTests {
  private func action(_ key: Key) -> ViewerAction? { keyAction(key, rowHeightPx: 30, viewHeightPx: 1000) }

  @Test func keysScrollJumpToggleAndQuit() {
    #expect(action(.char("j")) == .scroll(byPx: 90) && action(.down) == .scroll(byPx: 90))
    #expect(action(.char("k")) == .scroll(byPx: -90) && action(.up) == .scroll(byPx: -90))
    #expect(action(.char(" ")) == .scroll(byPx: 900) && action(.pageDown) == .scroll(byPx: 900))
    #expect(action(.char("b")) == .scroll(byPx: -900) && action(.pageUp) == .scroll(byPx: -900))
    #expect(action(.char("g")) == .jumpToTop && action(.home) == .jumpToTop)
    #expect(action(.char("G")) == .jumpToEnd && action(.end) == .jumpToEnd)
    #expect(action(.char("r")) == .toggleMode)
    #expect(action(.control("c")) == .quit)
    // `q` does nothing: only Ctrl-C quits.
    #expect(action(.char("q")) == nil)
    #expect(action(.char("x")) == nil && action(.control("d")) == nil && action(.command("c")) == nil)
  }

  /// Scale 2, a 1200 px pane, a 30 px bar and a 1000 px track: the reveal zone is x 1168 ..< 1200.
  private func scrollbar() -> ScrollbarModel {
    var s = ScrollbarModel(scale: 2)
    s.paneWidthPx = 1200
    s.trackTopPx = 30
    s.trackHeightPx = 1000
    return s
  }

  @Test func draggingTheThumbKeepsTheGrabPoint() {
    var drag = ScrollbarDrag()
    let s = scrollbar()
    // Thumb 200 long at 30: travel 800 for a max offset of 4000, so 1 px of thumb is 5 px of page.
    let press = drag.press(x: 1190, y: 80, scrollbar: s, thumbTop: 30, thumbLength: 200, maxOffset: 4000)
    #expect(press == .grabbedThumb)
    #expect(drag.offset(pointerY: 180, scrollbar: s, thumbLength: 200, maxOffset: 4000) == 500)
    #expect(drag.offset(pointerY: 0, scrollbar: s, thumbLength: 200, maxOffset: 4000) == 0)
    #expect(drag.offset(pointerY: 5000, scrollbar: s, thumbLength: 200, maxOffset: 4000) == 4000)
    drag.release()
    #expect(drag.offset(pointerY: 180, scrollbar: s, thumbLength: 200, maxOffset: 4000) == nil)
  }

  @Test func pressingTheTrackCentresTheThumbThereAndDrags() {
    var drag = ScrollbarDrag()
    let s = scrollbar()
    // Thumb middle to 530: thumb top 430, 400 px down the 800 px travel.
    let press = drag.press(x: 1180, y: 530, scrollbar: s, thumbTop: 30, thumbLength: 200, maxOffset: 4000)
    #expect(press == .jumped(toOffset: 2000))
    #expect(drag.isDragging)
    #expect(drag.offset(pointerY: 550, scrollbar: s, thumbLength: 200, maxOffset: 4000) == 2100)
  }

  @Test func pressesAwayFromTheScrollbarOrWithNoThumbMiss() {
    var drag = ScrollbarDrag()
    let s = scrollbar()
    let presses = [
      drag.press(x: 600, y: 300, scrollbar: s, thumbTop: 30, thumbLength: 200, maxOffset: 4000),
      drag.press(x: 1190, y: 10, scrollbar: s, thumbTop: 30, thumbLength: 200, maxOffset: 4000),  // the bar
      drag.press(x: 1190, y: 300, scrollbar: s, thumbTop: 30, thumbLength: 0, maxOffset: 0),  // no thumb
    ]
    #expect(presses == [.missed, .missed, .missed])
    #expect(!drag.isDragging)
  }
}
