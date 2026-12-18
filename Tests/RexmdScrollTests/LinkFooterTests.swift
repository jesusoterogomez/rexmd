import RexmdScroll
import Testing

@Suite struct LinkFooterTests {
  private func place(pointer: (x: Int, y: Int)?) -> LinkFooterPlace {
    linkFooterPlace(widthPx: 300, heightPx: 40, paneHeightPx: 1000, rightLimitPx: 1200, insetPx: 16, pointer: pointer)
  }

  @Test func theFooterSitsAtTheBottomLeftInsetFromTheEdges() {
    #expect(place(pointer: nil) == LinkFooterPlace(x: 16, y: 944, isRight: false))
    #expect(place(pointer: (x: 600, y: 500)) == LinkFooterPlace(x: 16, y: 944, isRight: false))
  }

  @Test func thePointerOverItsLeftHandSpotMovesItToTheBottomRight() {
    // Over the box's area: inside x 16..<316, y 944..<984.
    let right = LinkFooterPlace(x: 1200 - 16 - 300, y: 944, isRight: true)
    #expect(place(pointer: (x: 16, y: 944)) == right)
    #expect(place(pointer: (x: 315, y: 983)) == right)
    // Just outside it, it stays left.
    #expect(place(pointer: (x: 316, y: 960)).isRight == false)
    #expect(place(pointer: (x: 100, y: 943)).isRight == false)
    #expect(place(pointer: (x: 100, y: 984)).isRight == false)
  }

  @Test func theRightHandSpotStaysLeftOfTheScrollbarAndInsideThePane() {
    let narrow = linkFooterPlace(
      widthPx: 300, heightPx: 40, paneHeightPx: 1000, rightLimitPx: 320, insetPx: 16, pointer: (x: 20, y: 950))
    #expect(narrow.x == 16)
  }

  @Test func theLabelKeepsTheHintAndShortensOnlyTheDestination() {
    let width: (String) -> Double = { Double($0.count) }
    #expect(linkFooterLabel(destination: "#top", hint: nil, maxWidth: 50, width: width) == "#top")
    #expect(linkFooterLabel(destination: "#top", hint: "hint", maxWidth: 50, width: width) == "#top  ·  hint")
    let shortened = linkFooterLabel(destination: String(repeating: "a", count: 80), hint: "hint", maxWidth: 30, width: width)
    #expect(shortened.hasSuffix("  ·  hint"))
    #expect(shortened.count <= 30)
    #expect(shortened.contains("…"))
    #expect(linkFooterLabel(destination: "https://example.com", hint: "hint", maxWidth: 5, width: width) == "hint")
  }
}
