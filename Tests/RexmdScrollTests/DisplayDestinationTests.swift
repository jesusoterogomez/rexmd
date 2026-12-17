import RexmdScroll
import Testing

@Suite struct DisplayDestinationTests {
  func characters(_ text: String) -> Double { Double(text.count) }

  @Test func aDestinationThatFitsIsShownWhole() {
    #expect(displayDestination("https://example.com/a", maxWidth: 40, width: characters) == "https://example.com/a")
    #expect(displayDestination("#usage", maxWidth: 6, width: characters) == "#usage")
  }

  @Test func aLongURLIsCutInTheMiddleKeepingBothEnds() {
    let url = "https://example.com/some/long/path/to/page#section"
    let shown = displayDestination(url, maxWidth: 24, width: characters)
    #expect(shown.count == 24 && shown.contains("…"))
    #expect(shown.hasPrefix("https://exam") && shown.hasSuffix("#section"))
    // The widest fit: one more kept character would not fit.
    #expect(displayDestination(url, maxWidth: 23, width: characters).count == 23)
  }

  @Test func nothingFitsShowsNothing() {
    #expect(displayDestination("https://example.com", maxWidth: 0, width: characters) == "")
  }

  @Test func aFilePathCollapsesItsMiddleDirectoriesAsThePathDoes() {
    let path = "/Users/j/first/second/third/parent/file.md"
    #expect(
      displayDestination(path, maxWidth: 23, width: characters)
        == displayPath(path, home: "", maxWidth: 23, width: characters))
    #expect(displayDestination("~/a/b.md", maxWidth: 40, width: characters) == "~/a/b.md")
  }
}
