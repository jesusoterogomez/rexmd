import Darwin
import Foundation
import Testing
@testable import RexmdViewer

@Suite struct SharedTilePoolTests {
  /// Objects are made in the background once one is asked for, already filled with the pixel asked for, each handed
  /// over once; closing hands back the names of those not taken, and nothing more is made or handed over after it.
  @Test func objectsAreMadeAheadFilledAndHandedOverOnce() async throws {
    let pool = SharedTilePool(capacity: 2)
    let kind = SharedTilePool.Kind(bytes: 64, pattern: 0x1122_3344)
    #expect(pool.take(kind) == nil)   // nothing made yet; asking starts the making
    try await waitUntil { pool.readyCount == 2 }

    let first = try #require(pool.take(kind))
    let second = try #require(pool.take(kind))
    #expect(first.name != second.name)
    for object in [first, second] {
      #expect(object.bytes == 64)
      let bytes = Array(UnsafeRawBufferPointer(start: object.memory, count: object.bytes))
      #expect(bytes == [[UInt8]](repeating: [0x44, 0x33, 0x22, 0x11], count: 16).flatMap { $0 })
      #expect(sharedObjectExists(object.name))
      munmap(object.memory, object.bytes)
      unlinkSharedTile(object.name)
    }

    // Taking asked for more; closing waits for one being made and hands back those not taken.
    try await waitUntil { pool.readyCount == 2 }
    let left = pool.close(wait: 1)
    #expect(left.count == 2)
    for name in left {
      #expect(sharedObjectExists(name))
      unlinkSharedTile(name)
      #expect(!sharedObjectExists(name))
    }
    #expect(pool.take(kind) == nil)
    #expect(pool.readyCount == 0)
  }

  /// Objects made for one size and background are not handed over for another.
  @Test func objectsOfAnotherKindAreNotHandedOver() async throws {
    let pool = SharedTilePool(capacity: 1)
    let small = SharedTilePool.Kind(bytes: 64, pattern: 1), large = SharedTilePool.Kind(bytes: 128, pattern: 2)
    _ = pool.take(small)
    try await waitUntil { pool.readyCount == 1 }
    #expect(pool.take(large) == nil)
    try await waitUntil { pool.readyCount == 1 }
    let object = try #require(pool.take(large))
    #expect(object.bytes == 128)
    #expect(object.memory.load(fromByteOffset: 124, as: UInt32.self) == UInt32(2).littleEndian)
    munmap(object.memory, object.bytes)
    unlinkSharedTile(object.name)
    for name in pool.close(wait: 1) { unlinkSharedTile(name) }
  }
}

@Suite struct TerminalSessionTileTests {
  /// Sessions that have begun leaving keep their lock for good, as before an exit, so they are kept alive here.
  nonisolated(unsafe) private static var leftSessions: [TerminalSession] = []

  /// A tile's object comes from the pool once one is ready, already filled with the background; until then it is made
  /// on the spot and the drawing is told it is not filled. Leaving hands over both those given to the terminal and
  /// those made ahead.
  @Test func tilesUseObjectsMadeAheadAndLeavingUnlinksThemAll() async throws {
    let session = TerminalSession()
    Self.leftSessions.append(session)
    let background: UInt32 = 0xFF20_1008
    var filled: [Bool] = []
    let fill: (SharedObject, Bool) -> Void = { object, isFilled in
      filled.append(isFilled)
      if isFilled { #expect(object.memory.load(as: UInt32.self) == background.littleEndian) }
      releaseSharedObject(object)
    }
    let first = try #require(session.shareTile(widthPx: 4, heightPx: 2, background: background, at: 0, fill: fill))
    try await waitUntil { session.tilePool.readyCount == session.tilePool.capacity }
    let second = try #require(session.shareTile(widthPx: 4, heightPx: 2, background: background, at: 0, fill: fill))
    #expect(filled == [false, true])

    let leaving = try #require(session.beginLeaving(wait: 1))
    #expect(leaving.names.starts(with: [first, second]))
    #expect(leaving.names.count >= 2 + session.tilePool.capacity - 1)
    for name in leaving.names {
      #expect(sharedObjectExists(name))
      unlinkSharedTile(name)
      #expect(!sharedObjectExists(name))
    }
  }
}

/// Waits up to 5 seconds for `condition`, checking every 5 ms.
private func waitUntil(_ condition: () -> Bool) async throws {
  let deadline = Date().addingTimeInterval(5)
  while !condition() {
    try #require(Date() < deadline, "the condition held within 5 s")
    try await Task.sleep(for: .milliseconds(5))
  }
}
