import CoreGraphics
import RexmdScroll
import Testing

@Suite struct ChromeLayoutTests {
  // MARK: the brief's tests

  @Test func pathTruncation() {
    #expect(displayPath("/Users/j/a b/файл.md", home: "/Users/j", maxCharacters: 40) == "~/a b/файл.md")
    #expect(displayPath("/Users/j/very/long/path/to/file.md", home: "/Users/j", maxCharacters: 12) == "…/to/file.md")
    #expect(displayPath("/etc/x.md", home: "/Users/j", maxCharacters: 40) == "/etc/x.md")
    #expect(displayPath("/Users/j/a.md", home: "/Users/j", maxCharacters: 0) == "")
  }

  @Test func toggleHitTesting() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    #expect(l.mode(atX: Int(l.rawSegment.midX), y: 10) == .raw)
    #expect(l.mode(atX: Int(l.previewSegment.midX), y: 10) == .preview)
    #expect(l.mode(atX: 100, y: 10) == nil)
    #expect(l.mode(atX: Int(l.rawSegment.midX), y: 40) == nil)
    // The brief's `== 1200 - 20` fails although maxX is 1180: `#expect` captures `1200 - 20` on its own, as an Int,
    // and compares a CGFloat with an Int as unequal.
    #expect(l.previewSegment.maxX == CGFloat(1200 - 20))
  }

  // MARK: home folder and truncation

  /// Only the home folder itself or a path inside it becomes `~`; a sibling whose name merely starts with the home
  /// folder's name keeps its path. A trailing slash on the home folder changes nothing.
  @Test func homeIsReplacedOnlyAtAPathBoundary() {
    #expect(displayPath("/Users/j", home: "/Users/j", maxCharacters: 40) == "~")
    #expect(displayPath("/Users/j/a.md", home: "/Users/j/", maxCharacters: 40) == "~/a.md")
    #expect(displayPath("/Users/jx/a.md", home: "/Users/j", maxCharacters: 40) == "/Users/jx/a.md")
    #expect(displayPath("/a.md", home: "/", maxCharacters: 40) == "/a.md")
    #expect(displayPath("/a.md", home: "", maxCharacters: 40) == "/a.md")
  }

  /// Truncation counts characters as a reader sees them, so a flag or an accented letter is one character and is
  /// never split.
  @Test func truncationCountsCharactersNotCodeUnits() {
    // 8 characters, 12 UTF-16 units: a two-scalar flag and an e with a combining acute accent.
    let path = "/x/\u{1F1E9}\u{1F1F0}e\u{301}.md"
    #expect(displayPath(path, home: "/Users/j", maxCharacters: 8) == path)
    #expect(displayPath(path, home: "/Users/j", maxCharacters: 6) == "…\u{1F1E9}\u{1F1F0}e\u{301}.md")
    #expect(displayPath(path, home: "/Users/j", maxCharacters: 5) == "…e\u{301}.md")
    #expect(displayPath("/Users/j/a.md", home: "/Users/j", maxCharacters: 1) == "…")
    #expect(displayPath("/Users/j/a.md", home: "/Users/j", maxCharacters: -3) == "")
  }

  // MARK: geometry

  /// The path runs from 12 pt to 12 pt before the toggle; the bar is one cell tall with the progress strip in its
  /// bottom 2 pt, and the segments, 64 pt each and side by side, stay above the strip.
  @Test func barGeometry() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    #expect(l.barHeightPx == 30)
    #expect(l.progressHeightPx == 4)
    #expect(l.pathLeftPx == 24)
    #expect(l.pathMaxWidthPx == Int(l.rawSegment.minX) - 24 - 24)
    #expect(l.rawSegment.width == 128 && l.previewSegment.width == 128)
    #expect(l.rawSegment.maxX == l.previewSegment.minX)
    #expect(l.rawSegment.minY > 0 && l.rawSegment.maxY <= CGFloat(30 - 4))
    #expect(l.rawSegment.minY == l.previewSegment.minY && l.rawSegment.height == l.previewSegment.height)
  }

  /// A pane too narrow for the toggle and its margins gives the path no room and shrinks the segments, equally, to fit
  /// between 10 pt margins; neither ever has a negative width.
  @Test func narrowPane() {
    let narrow = ChromeLayout(paneWidthPx: 200, cellHeightPx: 30, scale: 2)
    #expect(narrow.pathMaxWidthPx == 0)
    #expect(narrow.rawSegment.minX == 20)
    #expect(narrow.rawSegment.width == narrow.previewSegment.width)
    #expect(narrow.previewSegment.maxX == 180)
    for widthPt in [60, 120] {
      let l = ChromeLayout(paneWidthPx: widthPt * 2, cellHeightPx: 30, scale: 2)
      #expect(l.pathMaxWidthPx == 0, "\(widthPt) pt")
      #expect(l.rawSegment.minX == 20 && l.previewSegment.maxX == CGFloat(widthPt * 2 - 20), "\(widthPt) pt")
      #expect(l.rawSegment.width == CGFloat(widthPt * 2 - 40) / 2, "\(widthPt) pt")
      #expect(l.rawSegment.maxX == l.previewSegment.minX, "\(widthPt) pt")
    }
    let tiny = ChromeLayout(paneWidthPx: 10, cellHeightPx: 30, scale: 2)
    #expect(tiny.pathMaxWidthPx == 0)
    #expect(tiny.rawSegment.width == 0 && tiny.previewSegment.width == 0)
    #expect(tiny.rawSegment.minX >= 0)
    #expect(tiny.mode(atX: 0, y: 10) == nil)
  }
}
