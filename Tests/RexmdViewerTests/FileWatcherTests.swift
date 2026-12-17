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

/// Waits until `condition` holds, checking every 10 ms, for at most `seconds`. Returns whether it held.
@discardableResult private func eventually(within seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while !condition() {
    guard Date() < deadline else { return false }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return true
}

private func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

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
    #expect(await eventually { counter.value >= 1 })
    let afterFirst = counter.value
    try "three".write(to: file, atomically: true, encoding: .utf8)    // must still be followed
    #expect(await eventually { counter.value > afterFirst })
    let afterSecond = counter.value
    try FileManager.default.removeItem(at: file)
    #expect(await eventually { counter.value > afterSecond })         // the deletion is a change too
    let afterDelete = counter.value
    try "back".write(to: file, atomically: false, encoding: .utf8)    // recreated
    #expect(await eventually { counter.value > afterDelete })
    watcher.stop()
  }

  /// The file's directory removed and made again (`git checkout` of a branch without it, `rm -rf docs` and
  /// regenerate): the file is followed once it is back.
  @Test func followsAFileWhoseDirectoryIsRemovedAndMadeAgain() async throws {
    let root = try temporaryDirectory()
    let docs = root.appendingPathComponent("docs"), file = docs.appendingPathComponent("a.md")
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
    try "one".write(to: file, atomically: false, encoding: .utf8)
    let counter = Counter()
    let watcher = FileWatcher(url: file) { counter.increment() }
    try FileManager.default.removeItem(at: docs)
    #expect(await eventually { counter.value >= 1 })
    let afterRemoval = counter.value
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
    try "two".write(to: file, atomically: false, encoding: .utf8)
    #expect(await eventually { counter.value > afterRemoval }, "made again")
    let afterReturn = counter.value
    // Followed from then on, writes included.
    try append(" more", to: file)
    #expect(await eventually { counter.value > afterReturn }, "appended to once back")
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
      let before = reports
      #expect(await eventually { counter.value > before }, step)
      // Let the burst end, so its last report is not taken for the next step's.
      try await Task.sleep(for: .milliseconds(150))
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

  /// A burst of writes is reported once it has been quiet for 80 ms: as many reports as quiet gaps in it, plus one.
  @Test func aBurstOfWritesIsReportedOnce() async throws {
    let file = try temporaryDirectory().appendingPathComponent("a.md")
    try "start\n".write(to: file, atomically: false, encoding: .utf8)
    let counter = Counter()
    let watcher = FileWatcher(url: file) { counter.increment() }
    var writtenAt: [Double] = []
    for i in 0..<10 {
      try append("line \(i)\n", to: file)
      writtenAt.append(now())
      try await Task.sleep(for: .milliseconds(20))
    }
    // Quiet once no report has come for 300 ms.
    var seen = -1, quietSince = now()
    while now() - quietSince < 0.3 {
      if counter.value != seen { (seen, quietSince) = (counter.value, now()) }
      try await Task.sleep(for: .milliseconds(10))
    }
    // A busy machine can sleep far past 20 ms; such a pause ends a burst. Gaps near 80 ms may go either way.
    let gaps = zip(writtenAt, writtenAt.dropFirst()).map { $1 - $0 }
    let surelyQuiet = gaps.filter { $0 > 0.09 }.count, maybeQuiet = gaps.filter { $0 > 0.07 }.count
    #expect((1 + surelyQuiet...1 + maybeQuiet).contains(counter.value), "reports \(counter.value), gaps \(gaps)")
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
    // 500 ms by design; 527 ms has been measured on a busy machine.
    #expect(gaps.allSatisfy { $0 < 0.8 }, "gaps \(gaps)")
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
    #expect(await eventually { counter.value >= 1 })
    try await Task.sleep(for: .milliseconds(150))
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
