import Foundation
import RexmdViewer
import Testing
import os

/// Counts calls from the main queue, with their times; read from the test's own thread.
private final class Counter: Sendable {
  private let times = OSAllocatedUnfairLock(initialState: [Double]())

  var value: Int { times.withLock { $0.count } }
  var reportTimes: [Double] { times.withLock { $0 } }

  func increment() {
    let t = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    times.withLock { $0.append(t) }
  }
}

private func temporaryDirectory() throws -> URL {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

private func append(_ text: String, to file: URL) throws {
  let handle = try FileHandle(forWritingTo: file)
  try handle.seekToEnd()
  try handle.write(contentsOf: Data(text.utf8))
  try handle.close()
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

  /// A link in one directory to a file in another: the file renamed away and made again (an editor's backup-and-write
  /// save), then appended to, then replaced atomically, is followed each time; so is the link pointed elsewhere.
  @Test func followsTheFileASymbolicLinkLeadsTo() async throws {
    let targets = try temporaryDirectory(), links = try temporaryDirectory()
    let target = targets.appendingPathComponent("target.md"), other = targets.appendingPathComponent("other.md")
    let link = links.appendingPathComponent("link.md")
    try "one".write(to: target, atomically: false, encoding: .utf8)
    try "other".write(to: other, atomically: false, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let counter = Counter()
    let watcher = FileWatcher(url: link) { counter.increment() }
    var reports = 0
    func expectReport(_ step: Comment) async throws {
      try await Task.sleep(for: .milliseconds(250))
      #expect(counter.value > reports, step)
      reports = counter.value
    }
    try FileManager.default.moveItem(at: target, to: targets.appendingPathComponent("target.md~"))
    try await Task.sleep(for: .milliseconds(5))
    try "two".write(to: target, atomically: false, encoding: .utf8)
    try await expectReport("renamed away and made again")
    try append(" more", to: target)
    try await expectReport("appended to after that")
    try "three".write(to: target, atomically: true, encoding: .utf8)
    try await expectReport("replaced atomically after that")
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    try await expectReport("the link pointed elsewhere")
    try append(" more", to: other)
    try await expectReport("the new target appended to")
    watcher.stop()
  }

  /// A burst of writes is reported once it has been quiet for 80 ms.
  @Test func aBurstOfWritesIsReportedOnce() async throws {
    let file = try temporaryDirectory().appendingPathComponent("a.md")
    try "start\n".write(to: file, atomically: false, encoding: .utf8)
    let counter = Counter()
    let watcher = FileWatcher(url: file) { counter.increment() }
    for i in 0..<10 {
      try append("line \(i)\n", to: file)
      try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(counter.value == 1)
    watcher.stop()
  }

  /// A slow stream that never pauses for 80 ms is still reported at least every 500 ms.
  @Test func aContinuousStreamIsReportedAtLeastEvery500ms() async throws {
    let file = try temporaryDirectory().appendingPathComponent("a.md")
    try "start\n".write(to: file, atomically: false, encoding: .utf8)
    let counter = Counter()
    let watcher = FileWatcher(url: file) { counter.increment() }
    let start = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    for i in 0..<32 {
      try append("line \(i)\n", to: file)
      try await Task.sleep(for: .milliseconds(50))
    }
    let times = counter.reportTimes
    #expect(times.count >= 3)
    let gaps = zip([start] + times, times).map { $1 - $0 }
    #expect(gaps.allSatisfy { $0 < 0.6 }, "gaps \(gaps)")
    watcher.stop()
  }

  /// Truncating the file (`: > file.md`) changes only its attributes; it is still reported. Reading it is not.
  @Test func truncationIsReportedAndReadingIsNot() async throws {
    let file = try temporaryDirectory().appendingPathComponent("a.md")
    try "# Title\n\nText.\n".write(to: file, atomically: false, encoding: .utf8)
    let counter = Counter()
    let watcher = FileWatcher(url: file) { counter.increment() }
    for _ in 0..<5 { _ = try Data(contentsOf: file) }
    try await Task.sleep(for: .milliseconds(200))
    #expect(counter.value == 0)
    #expect(truncate(file.path, 0) == 0)
    try await Task.sleep(for: .milliseconds(200))
    #expect(counter.value == 1)
    watcher.stop()
  }

  /// An empty file is an empty document, shown as an empty page; only a file that cannot be read is missing.
  @Test func anEmptyFileIsAnEmptyDocument() throws {
    let dir = try temporaryDirectory()
    let empty = dir.appendingPathComponent("empty.md")
    try Data().write(to: empty)
    let document = try #require(readDocument(at: empty))
    #expect(document.blocks.isEmpty)
    #expect(readDocument(at: dir.appendingPathComponent("missing.md")) == nil)
  }

  @Test func changesAreReportedWhenQuietOrAtTheLatestAfter500ms() {
    var debounce = ChangeDebounce()
    #expect(debounce.reportAt == nil)
    debounce.change(at: 10.0)
    #expect(abs((debounce.reportAt ?? 0) - 10.08) < 1e-9)
    debounce.change(at: 10.05)
    #expect(!debounce.isDue(at: 10.12))          // quiet for 70 ms only
    #expect(debounce.isDue(at: 10.13))
    // A change every 50 ms: never 80 ms quiet, so reported 500 ms after the first.
    debounce.reported()
    for i in 0..<20 { debounce.change(at: 20.0 + Double(i) * 0.05) }
    #expect(debounce.reportAt == 20.5)
    debounce.reported()
    #expect(debounce.reportAt == nil)
  }
}
