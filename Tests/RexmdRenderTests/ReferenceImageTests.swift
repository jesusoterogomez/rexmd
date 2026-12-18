import Foundation
import Testing

/// The reference machinery itself: what `matchesReference` relies on to catch stale files.
@Suite struct ReferenceImageTests {
  @Test func referencesBeyondTheTileCountAreStale() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let names = [
      "sample-dark-0.png", "sample-dark-1.png", "sample-dark-2.png", "sample-dark-10.png", "sample-dark-2.actual.png",
      "sample-light-5.png",
    ]
    for name in names { try Data().write(to: directory.appendingPathComponent(name)) }
    #expect(
      try staleReferences(in: directory, prefix: "sample-dark-", tileCount: 2) == [
        "sample-dark-2.png", "sample-dark-10.png",
      ])
    #expect(try staleReferences(in: directory, prefix: "sample-dark-", tileCount: 11).isEmpty)
  }

  /// The references in the folder itself are for the macOS its `macos-version` names; another macOS has a folder of
  /// its own, and so does every macOS when no version is named.
  @Test func eachMajorMacOSHasItsOwnReferences() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(referencesFolder(in: directory, macOS: 26) == directory.appendingPathComponent("macos-26"))
    try Data("26\n".utf8).write(to: directory.appendingPathComponent("macos-version"))
    #expect(referencesFolder(in: directory, macOS: 26) == directory)
    #expect(referencesFolder(in: directory, macOS: 27) == directory.appendingPathComponent("macos-27"))
    // A version with no folder yet has no stale references.
    #expect(try staleReferences(in: directory.appendingPathComponent("macos-27"), prefix: "sample-", tileCount: 0) == [])
  }

  @Test func passingComparisonDeletesTheDrawingLeftByAnEarlierMismatch() throws {
    // Under `REXMD_RECORD=1` every comparison records instead, which this test does not cover.
    guard !isRecordingReferences else { return }
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let pixels = Pixels(width: 2, height: 1, bytes: [10, 20, 30, 255, 40, 50, 60, 255])
    try writePNG(pixels, to: directory.appendingPathComponent("tile.png"))
    let actual = directory.appendingPathComponent("tile.actual.png")
    try writePNG(Pixels(width: 2, height: 1, bytes: [UInt8](repeating: 255, count: 8)), to: actual)
    try expectMatchesReference(pixels, "tile.png", tolerance: 0, in: directory)
    #expect(!FileManager.default.fileExists(atPath: actual.path))
  }
}

/// A new empty directory under the system's temporary directory.
private func temporaryDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-tests-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}
