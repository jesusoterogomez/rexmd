import CoreGraphics
import RexmdScroll
import Testing

@Suite struct FindPanelLayoutTests {
  /// A pane 600 pt wide at scale 2 (1200 px): a 76 px bar, the scrollbar's column from 1174 px.
  private func wide() -> FindPanelLayout {
    FindPanelLayout(paneWidthPx: 1200, barHeightPx: 76, rightLimitPx: 1174, scale: 2)!
  }

  /// 320 pt wide and 36 pt tall, 8 pt under the bar, ending 4 pt left of the scrollbar's column: right-aligned.
  @Test func thePanelFloatsAtTheTopRightUnderTheBar() {
    let layout = wide()
    #expect(layout.box == CGRect(x: 1174 - 8 - 640, y: 76 + 16, width: 640, height: 72))
    #expect(layout.box.maxX == 1166 && layout.box.maxX < 1174)
  }

  @Test func theButtonsAreRightAlignedFullHeightAndInOrder() {
    let layout = wide()
    for button in [layout.previousButton, layout.nextButton, layout.closeButton] {
      #expect(button.width == 60 && button.minY == layout.box.minY && button.height == layout.box.height)
      #expect(layout.box.contains(button))
    }
    #expect(layout.previousButton.maxX == layout.nextButton.minX && layout.nextButton.maxX == layout.closeButton.minX)
    // 6 pt of padding after the close button; the divider and the text's room lie left of the buttons.
    #expect(layout.closeButton.maxX == layout.box.maxX - 12)
    #expect(layout.dividerX < layout.previousButton.minX)
    #expect(layout.textLeftPx < layout.textRightPx && layout.textRightPx < layout.dividerX)
  }

  @Test func targetsAreTheButtonsTheFieldOrNothing() {
    let layout = wide()
    func target(_ r: CGRect) -> FindPanelTarget? { layout.target(atX: Int(r.midX), y: Int(r.midY)) }
    #expect(target(layout.previousButton) == .previous)
    #expect(target(layout.nextButton) == .next)
    #expect(target(layout.closeButton) == .close)
    #expect(layout.target(atX: Int(layout.textLeftPx), y: Int(layout.box.midY)) == .field)
    // A button answers along the panel's whole height, so a click just above or below an icon lands.
    #expect(layout.target(atX: Int(layout.nextButton.midX), y: Int(layout.box.minY)) == .next)
    #expect(layout.target(atX: Int(layout.nextButton.midX), y: Int(layout.box.maxY) - 1) == .next)
    // Outside: above, below, left, and right of the panel, and over the bar.
    #expect(layout.target(atX: Int(layout.nextButton.midX), y: Int(layout.box.minY) - 1) == nil)
    #expect(layout.target(atX: Int(layout.nextButton.midX), y: Int(layout.box.maxY)) == nil)
    #expect(layout.target(atX: Int(layout.box.minX) - 1, y: Int(layout.box.midY)) == nil)
    #expect(layout.target(atX: Int(layout.box.maxX), y: Int(layout.box.midY)) == nil)
    #expect(layout.target(atX: Int(layout.nextButton.midX), y: 10) == nil)
    #expect(FindPanelTarget.previous.isButton && !FindPanelTarget.field.isButton)
  }

  /// In a narrow pane the panel narrows, always ending at the same place and never wider than the page area less margins.
  @Test func aNarrowPaneNarrowsThePanel() {
    for widthPt in [160, 200, 250, 300, 340, 420, 600, 1400] {
      let limit = widthPt * 2 - 26
      guard let layout = FindPanelLayout(paneWidthPx: widthPt * 2, barHeightPx: 76, rightLimitPx: limit, scale: 2) else {
        Issue.record("\(widthPt) pt has no panel")
        continue
      }
      #expect(layout.box.width <= 640, "\(widthPt) pt")
      #expect(layout.box.minX >= 16 && layout.box.maxX <= CGFloat(limit) - 8, "\(widthPt) pt")
      #expect(layout.previousButton.minX > layout.box.minX, "\(widthPt) pt")
      #expect(layout.textLeftPx < layout.textRightPx, "\(widthPt) pt")
    }
    let narrow = FindPanelLayout(paneWidthPx: 300, barHeightPx: 76, rightLimitPx: 274, scale: 2)!
    #expect(narrow.box.width == CGFloat(274 - 8 - 16) && narrow.box.minX == 16)
    // With no room for the buttons there is no panel.
    #expect(FindPanelLayout(paneWidthPx: 200, barHeightPx: 76, rightLimitPx: 174, scale: 2) == nil)
    #expect(FindPanelLayout(paneWidthPx: 10, barHeightPx: 76, rightLimitPx: 0, scale: 2) == nil)
  }

  @Test func theLayoutScalesWithTheDisplay() {
    let one = FindPanelLayout(paneWidthPx: 600, barHeightPx: 38, rightLimitPx: 587, scale: 1)!
    #expect(one.box == CGRect(x: 587 - 4 - 320, y: 38 + 8, width: 320, height: 36))
    #expect(one.closeButton.width == 30)
  }
}
