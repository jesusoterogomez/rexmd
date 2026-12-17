import Darwin
import Foundation
import RexmdTerminal
import os

/// The controlling terminal: raw input mode and the viewer's modes on the way in, both undone on the way out, whole
/// writes to standard output, and the shared memory to unlink on exit.
///
/// Usable from any thread, so a signal handled off the main thread can restore the terminal while the main thread is
/// busy. Writes are serialized: the leave sequence never lands inside a frame being written.
final class TerminalSession: Sendable {
  private struct State: Sendable {
    var original: termios?
    var sharedMemory = SharedMemoryLedger()
    var isLeaving = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let writeLock = NSLock()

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
    guard !text.isEmpty else { return }
    writeLock.lock()
    defer { writeLock.unlock() }
    guard !state.withLock({ $0.isLeaving }) else { return }
    Self.writeAll(text)
  }

  /// Records a shared memory object handed to the terminal, made at `t`, and unlinks the ones too old to be read.
  func recordShared(_ name: String, at t: Double) {
    for expired in state.withLock({ $0.sharedMemory.record(name, at: t) }) { unlinkSharedTile(expired) }
  }

  /// `TerminalModes.leave` (which also deletes every image), the input mode from before `enter`, then unlinks the
  /// shared memory the terminal may not have read, and exits with status 0. Waits at most 0.25 s for a write in
  /// progress to finish. A second caller waits for the first to exit.
  func leaveAndExit() -> Never {
    let alreadyLeaving = state.withLock { state -> Bool in
      defer { state.isLeaving = true }
      return state.isLeaving
    }
    if alreadyLeaving {
      while true { pause() }
    }
    // Held to the end, so no frame starts after the leave sequence.
    _ = writeLock.lock(before: Date(timeIntervalSinceNow: 0.25))
    let (original, names) = state.withLock { ($0.original, $0.sharedMemory.takeAll()) }
    Self.writeAll(TerminalModes.leave)
    if var original {
      tcsetattr(STDIN_FILENO, TCSANOW, &original)
    }
    for name in names { unlinkSharedTile(name) }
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
