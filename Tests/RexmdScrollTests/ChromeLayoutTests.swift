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

  /// Middle directories go first, into one `…` component, keeping the start and the directories next to the file;
  /// then the start; the file name is cut only when nothing else fits.
  @Test func pathCollapsesMiddleDirectoriesFirst() {
    let path = "/Users/j/first/second/third/parent/file.md"  // ~/first/second/third/parent/file.md: 35 characters
    func shown(_ maxCharacters: Int) -> String { displayPath(path, home: "/Users/j", maxCharacters: maxCharacters) }
    #expect(shown(35) == "~/first/second/third/parent/file.md")
    #expect(shown(34) == "~/first/…/third/parent/file.md")
    #expect(shown(29) == "~/first/…/parent/file.md")
    #expect(shown(23) == "…/parent/file.md")
    #expect(shown(15) == "…/file.md")
    #expect(shown(8) == "file.md")
    #expect(shown(6) == "file.…")
    #expect(shown(2) == "f…")
    #expect(shown(1) == "…")
    // Outside the home folder the path stays absolute, collapsed the same way from the root.
    #expect(displayPath("/opt/a/b/c/d.md", home: "/Users/j", maxCharacters: 13) == "/opt/…/c/d.md")
  }

  /// Widths come from the measure given, so wide characters count for more.
  @Test func pathFitsAMeasuredWidth() {
    // Each non-ASCII character counts as two units, ASCII as one.
    func width(_ text: String) -> Double { Double(text.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }) }
    let path = "/Users/j/документы/проект/заметки.md"
    #expect(displayPath(path, home: "/Users/j", maxWidth: 100, width: width) == "~/документы/проект/заметки.md")
    // "…/проект/заметки.md" is 2 + 1 + 12 + 1 + 7 * 2 + 3 = 33 units wide.
    #expect(displayPath(path, home: "/Users/j", maxWidth: 33, width: width) == "…/проект/заметки.md")
    #expect(displayPath(path, home: "/Users/j", maxWidth: 32, width: width) == "…/заметки.md")
    // "заметки.md" is 17 units; cut, 6 letters and the `…` take 14.
    #expect(displayPath(path, home: "/Users/j", maxWidth: 14, width: width) == "заметк…")
  }

  @Test func toggleHitTesting() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    #expect(l.mode(atX: Int(l.rawSegment.midX), y: 10) == .raw)
    #expect(l.mode(atX: Int(l.previewSegment.midX), y: 10) == .preview)
    #expect(l.mode(atX: 100, y: 10) == nil)
    #expect(l.mode(atX: Int(l.rawSegment.midX), y: 80) == nil)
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
    #expect(displayPath(path, home: "/Users/j", maxCharacters: 7) == "…/\u{1F1E9}\u{1F1F0}e\u{301}.md")
    #expect(displayPath(path, home: "/Users/j", maxCharacters: 5) == "\u{1F1E9}\u{1F1F0}e\u{301}.md")
    #expect(displayPath(path, home: "/Users/j", maxCharacters: 4) == "\u{1F1E9}\u{1F1F0}e\u{301}.…")
    #expect(displayPath(path, home: "/Users/j", maxCharacters: 2) == "\u{1F1E9}\u{1F1F0}…")
    #expect(displayPath("/Users/j/a.md", home: "/Users/j", maxCharacters: 1) == "…")
    #expect(displayPath("/Users/j/a.md", home: "/Users/j", maxCharacters: -3) == "")
  }

  // MARK: geometry

  /// The path runs from 12 pt to 12 pt before the toggle; the bar is 38 pt tall with the progress strip in its bottom
  /// 2 pt, and the segments, 84 pt by 26 pt each and side by side, are centred above the strip with 5 pt above and
  /// below them, at scales 1 and 2.
  @Test func barGeometry() {
    for (scale, cellHeightPx) in [(2.0, 30), (1.0, 15)] {
      func px(_ points: Double) -> Int { Int(points * scale) }
      let l = ChromeLayout(paneWidthPx: px(600), cellHeightPx: cellHeightPx, scale: scale)
      #expect(l.barHeightPx == px(38) && l.barHeightPx == ChromeLayout.barHeightPx(cellHeightPx: cellHeightPx, scale: scale))
      #expect(l.progressHeightPx == px(2))
      #expect(l.pathLeftPx == px(12))
      #expect(l.pathMaxWidthPx == Int(l.rawSegment.minX) - px(12) - px(12))
      #expect(l.rawSegment.width == CGFloat(px(84)) && l.previewSegment.width == CGFloat(px(84)))
      #expect(l.rawSegment.maxX == l.previewSegment.minX)
      #expect(l.rawSegment.height == CGFloat(px(26)))
      #expect(l.rawSegment.minY == CGFloat(px(5)), "scale \(scale)")
      #expect(CGFloat(l.barHeightPx - l.progressHeightPx) - l.rawSegment.maxY == CGFloat(px(5)), "scale \(scale)")
      #expect(l.rawSegment.minY == l.previewSegment.minY && l.rawSegment.height == l.previewSegment.height)
    }
    // Cells taller than 38 pt: the bar is one cell, the segments stay 26 pt and centred.
    let tall = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 90, scale: 2)
    #expect(tall.barHeightPx == 90 && tall.rawSegment.height == 52 && tall.rawSegment.minY == 17)
  }

  /// The toggle answers clicks along the whole height of the bar over each segment's width, which reaches below the
  /// first two 30 px rows.
  @Test func toggleAnswersAcrossTheTallerBar() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    #expect(l.mode(atX: Int(l.rawSegment.midX), y: 0) == .raw)
    #expect(l.mode(atX: Int(l.rawSegment.midX), y: 75) == .raw)
    #expect(l.mode(atX: Int(l.rawSegment.minX), y: 75) == .raw && l.mode(atX: Int(l.previewSegment.maxX) - 1, y: 0) == .preview)
    #expect(l.mode(atX: Int(l.rawSegment.midX), y: 76) == nil)
  }

  /// The find field is centred in a wide pane, up to 300 pt, and keeps clear of the toggle and the path's start; the path
  /// gets what is left up to 12 pt before it. In a narrower pane it moves left and shrinks, then takes the path's room,
  /// and in one too narrow for 80 pt it is not there.
  @Test func findFieldTakesTheCentreAndLeavesRoomForThePath() {
    let wide = ChromeLayout(paneWidthPx: 2400, cellHeightPx: 30, scale: 2)
    #expect(wide.findFieldBox.width == 600 && wide.findFieldBox.midX == 1200)
    #expect(wide.findFieldBox.height == wide.rawSegment.height && wide.findFieldBox.minY == wide.rawSegment.minY)
    #expect(wide.findPathMaxWidthPx == Int(wide.findFieldBox.minX) - 24 - wide.pathLeftPx)
    // 600 pt: the centred field would run into the toggle, so it moves left of it.
    let medium = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    #expect(medium.findFieldBox.maxX == medium.rawSegment.minX - 24)
    #expect(medium.findFieldBox.minX >= CGFloat(medium.pathLeftPx + 144))
    #expect(medium.findPathMaxWidthPx > 0 && medium.findPathMaxWidthPx < medium.pathMaxWidthPx)
    for widthPt in [260, 320, 400, 500, 640, 900, 1400] {
      let l = ChromeLayout(paneWidthPx: widthPt * 2, cellHeightPx: 30, scale: 2)
      let box = l.findFieldBox
      guard box.width > 0 else { continue }
      #expect(box.minX >= CGFloat(l.pathLeftPx) && box.maxX <= l.rawSegment.minX - 24, "\(widthPt) pt")
      #expect(box.width <= 600 && box.width >= 160, "\(widthPt) pt")
      #expect(CGFloat(l.pathLeftPx + l.findPathMaxWidthPx) <= box.minX, "\(widthPt) pt")
    }
    // Too narrow for the field: it is not drawn and the path keeps its room.
    let narrow = ChromeLayout(paneWidthPx: 400, cellHeightPx: 30, scale: 2)
    #expect(narrow.findFieldBox == .zero && narrow.findPathMaxWidthPx == narrow.pathMaxWidthPx)
    let tiny = ChromeLayout(paneWidthPx: 10, cellHeightPx: 30, scale: 2)
    #expect(tiny.findFieldBox == .zero)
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
