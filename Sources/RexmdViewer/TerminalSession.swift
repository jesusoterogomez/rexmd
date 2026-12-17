import Darwin
import Foundation
import RexmdTerminal
import os

/// The controlling terminal: raw input mode and the viewer's modes on the way in, both undone on the way out, whole
/// writes to standard output, and the shared memory to unlink on exit.
///
/// Usable from any thread, so a signal handled off the main thread can restore the terminal while the main thread is
/// busy. One lock covers every write and every shared memory object made and recorded, and leaving takes it and keeps
/// it: the leave sequence never lands inside a frame, and no object is made after the ledger is taken for unlinking.
final class TerminalSession: Sendable {
  private struct State: Sendable {
    var original: termios?
    var sharedMemory = SharedMemoryLedger()
    var isLeaving = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  /// Held while writing and while making and recording a shared memory object; held to the end once leaving.
  private let terminalLock = NSLock()
  /// How long leaving waits for a write in progress before it exits without the leave sequence.
  static let leaveWaitSeconds = 2.0

  private var isLeaving: Bool { state.withLock { $0.isLeaving } }

  /// Raw input (no echo, no line buffering, Ctrl-C as a byte rather than a signal), then `TerminalModes.enter`.
  func enter() {
    var attributes = termios()
    if tcgetattr(STDIN_FILENO, &attributes) == 0 {
      let original = attributes
      state.withLock { $0.original = original }
      cfmakeraw(&attributes)
      tcsetattr(STDIN_FILENO, TCSANOW, &attributes)
    }
    write(TerminalModes.enter)
  }

  /// Writes all of `text`. Nothing is written once leaving has begun.
  func write(_ text: String) {
    guard !text.isEmpty, !isLeaving else { return }
    terminalLock.lock()
    defer { terminalLock.unlock() }
    guard !isLeaving else { return }
    Self.writeAll(text)
  }

  /// Makes a shared memory object with `makeSharedTile` and records it for unlinking on exit, as one step that leaving
  /// cannot cut in two; unlinks recorded objects too old to have been read. Once leaving has begun it makes nothing and
  /// returns nil.
  func share(widthPx: Int, heightPx: Int, at t: Double, fill: (UnsafeMutableRawPointer) -> Void) -> String? {
    guard !isLeaving else { return nil }
    terminalLock.lock()
    defer { terminalLock.unlock() }
    guard !isLeaving else { return nil }
    let name = makeSharedTile(widthPx: widthPx, heightPx: heightPx, fill: fill)
    for expired in state.withLock({ $0.sharedMemory.record(name, at: t) }) { unlinkSharedTile(expired) }
    return name
  }

  /// Begins leaving: from now on nothing is written or made. Waits up to `wait` seconds for a write or a `share` in
  /// progress and then keeps the lock, never giving it back. Returns the objects to unlink and whether the lock was had,
  /// which it is unless a write has hung, as on a terminal that stopped reading; nil when leaving had already begun.
  func beginLeaving(wait: Double) -> (names: [String], hasLock: Bool)? {
    let alreadyLeaving = state.withLock { state -> Bool in
      defer { state.isLeaving = true }
      return state.isLeaving
    }
    guard !alreadyLeaving else { return nil }
    let hasLock = terminalLock.lock(before: Date(timeIntervalSinceNow: wait))
    return (state.withLock { $0.sharedMemory.takeAll() }, hasLock)
  }

  /// `TerminalModes.leave` (which also deletes every image), the input mode from before `enter`, then unlinks the
  /// shared memory the terminal may not have read, and exits with status 0. The leave sequence is written only with
  /// the lock held, so never inside a frame; a write hung for `leaveWaitSeconds` means exiting without it. A second
  /// caller waits for the first to exit.
  func leaveAndExit() -> Never {
    guard let leaving = beginLeaving(wait: Self.leaveWaitSeconds) else {
      while true { pause() }
    }
    if leaving.hasLock { Self.writeAll(TerminalModes.leave) }
    if var original = state.withLock({ $0.original }) {
      tcsetattr(STDIN_FILENO, TCSANOW, &original)
    }
    for name in leaving.names { unlinkSharedTile(name) }
    exit(0)
  }

  /// Writes all of `text` to standard output, retrying after interruptions and waiting (up to 100 ms at a time) while
  /// the terminal is not ready for more. Stops at an error such as a closed terminal.
  private static func writeAll(_ text: String) {
    var bytes = Array(text.utf8)
    var offset = 0
    bytes.withUnsafeMutableBytes { buffer in
      guard let base = buffer.baseAddress else { return }
      while offset < buffer.count {
        let written = Darwin.write(STDOUT_FILENO, base + offset, buffer.count - offset)
        if written > 0 {
          offset += written
        } else if written < 0, errno == EINTR {
          continue
        } else if written < 0, errno == EAGAIN {
          var ready = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
          guard poll(&ready, 1, 100) >= 0 || errno == EINTR else { return }
        } else {
          return
        }
      }
    }
  }
}

/// Seconds on a monotonic clock that does not advance while the Mac sleeps. Every time the viewer feeds the scroll
/// model comes from here.
func monotonicSeconds() -> Double {
  Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}

/// When this process started, in seconds since 1970; nil when the system does not say.
func processStartTime() -> Double? {
  var info = kinfo_proc()
  var size = MemoryLayout<kinfo_proc>.stride
  var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
  guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
  let start = info.kp_proc.p_un.__p_starttime
  return Double(start.tv_sec) + Double(start.tv_usec) / 1e6
}
