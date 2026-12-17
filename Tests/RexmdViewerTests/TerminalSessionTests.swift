import Darwin
import Testing
@testable import RexmdViewer

@Suite struct TerminalSessionTests {
  /// Sessions that have begun leaving keep their lock for good, as before an exit, so they are kept alive here.
  nonisolated(unsafe) private static var leftSessions: [TerminalSession] = []

  @Test func nothingMadeAfterLeavingBeginsSurvivesIt() throws {
    let session = TerminalSession()
    Self.leftSessions.append(session)
    let made = try #require(session.share(widthPx: 1, heightPx: 1, at: 0) { _ in })
    #expect(sharedObjectExists(made))

    let leaving = try #require(session.beginLeaving(wait: 1))
    #expect(leaving.hasLock)
    #expect(leaving.names == [made])   // what was made before is handed over for unlinking
    for name in leaving.names { unlinkSharedTile(name) }
    #expect(!sharedObjectExists(made))

    // From now on nothing is made: no object, and the drawing is not even started.
    var filled = false
    #expect(session.share(widthPx: 1, heightPx: 1, at: 1) { _ in filled = true } == nil)
    #expect(!filled)
    // Nor is anything queued for writing.
    session.write("not written")
    #expect(!session.isWriting)
    // A second caller does not leave again.
    #expect(session.beginLeaving(wait: 0) == nil)
  }
}

/// Whether a shared memory object named `name` exists. `shm_open` is variadic, which Swift cannot call; without
/// `O_CREAT` it reads only its two fixed arguments, so it is called through a two-argument C type.
func sharedObjectExists(_ name: String) -> Bool {
  typealias Open = @convention(c) (UnsafePointer<CChar>, Int32) -> Int32
  guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open") else { return false }
  let fd = name.withCString { unsafeBitCast(symbol, to: Open.self)($0, O_RDONLY) }
  if fd >= 0 { close(fd) }
  return fd >= 0
}
