import Foundation
import RexmdTerminal
import RexmdViewer
import Testing
import os

/// Counts calls from the main queue; read from the test's own thread.
private final class Counter: Sendable {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var value: Int { count.withLock { $0 } }

  func increment() { count.withLock { $0 += 1 } }
}

@Suite struct FileWatcherTests {
  @Test func followsAtomicReplace() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("a.md")
    try "one".write(to: file, atomically: false, encoding: .utf8)
    let counter = Counter()
    let watcher = FileWatcher(url: file) { counter.increment() }
    try "two".write(to: file, atomically: true, encoding: .utf8)      // write-new-and-rename
    try await Task.sleep(for: .milliseconds(200))
    #expect(counter.value >= 1)
    let afterFirst = counter.value
    try "three".write(to: file, atomically: true, encoding: .utf8)    // must still be followed
    try await Task.sleep(for: .milliseconds(200))
    #expect(counter.value > afterFirst)
    try FileManager.default.removeItem(at: file)
    try await Task.sleep(for: .milliseconds(100))
    try "back".write(to: file, atomically: false, encoding: .utf8)    // recreated
    try await Task.sleep(for: .milliseconds(200))
    #expect(counter.value > afterFirst + 1)
    watcher.stop()
  }
}

@Suite struct ReloadDecisionsTests {
  /// The new page replaces the shown one only once the reader's place and a view below it are laid out, so the swap
  /// lands on the exact place with every visible tile drawable.
  @Test func newPagesSwapInOnceLaidOutThroughThePlace() {
    func swaps(laidOut: CGFloat, complete: Bool = false, animating: Bool = false) -> Bool {
      canSwapIn(
        placeEndY: 50_000, viewHeightPx: 1_000, laidOutHeightPx: laidOut, isLayoutComplete: complete,
        isAnimating: animating)
    }
    #expect(!swaps(laidOut: 50_999))
    #expect(swaps(laidOut: 51_000))
    // Near the end the view reaches past the page: only a complete layout is exact there.
    #expect(swaps(laidOut: 50_500, complete: true))
    // A spring moving the view (as after `g`) is let finish first.
    #expect(!swaps(laidOut: 51_000, animating: true))
  }

  @Test func fileNotFoundIsCentredBelowTheBarInTheGivenColour() {
    let geometry = ViewerGeometry(pane: PaneSize(columns: 80, rows: 41, widthPx: 1280, heightPx: 1312))
    let notice = fileNotFoundNotice(geometry: geometry, color: RGB(r: 1, g: 2, b: 3))
    // Rows 2 to 41 hold the page; "File not found" is 14 columns.
    #expect(notice == "\u{1b}[21;34H\u{1b}[38;2;1;2;3mFile not found\u{1b}[39m")
    let narrow = ViewerGeometry(pane: PaneSize(columns: 8, rows: 4, widthPx: 128, heightPx: 128))
    #expect(fileNotFoundNotice(geometry: narrow, color: RGB(r: 1, g: 2, b: 3)).contains("[3;1H\u{1b}[38;2;1;2;3mFile not\u{1b}"))
  }
}
