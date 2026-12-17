import Darwin
import Foundation
import RexmdTerminal

/// The controlling terminal: raw input mode and the viewer's modes on the way in, both undone on the way out, and
/// whole writes to standard output.
@MainActor final class TerminalSession {
  private var original: termios?

  /// Raw input (no echo, no line buffering, Ctrl-C as a byte rather than a signal), then `TerminalModes.enter`.
  func enter() {
    var attributes = termios()
    if tcgetattr(STDIN_FILENO, &attributes) == 0 {
      original = attributes
      cfmakeraw(&attributes)
      tcsetattr(STDIN_FILENO, TCSANOW, &attributes)
    }
    write(TerminalModes.enter)
  }

  /// `TerminalModes.leave`, which also deletes every image, then the input mode from before `enter`.
  func leave() {
    write(TerminalModes.leave)
    if var original {
      tcsetattr(STDIN_FILENO, TCSANOW, &original)
    }
    original = nil
  }

  /// Writes all of `text`, retrying after interruptions. Stops at an error such as a closed terminal.
  func write(_ text: String) {
    guard !text.isEmpty else { return }
    var bytes = Array(text.utf8)
    var offset = 0
    bytes.withUnsafeMutableBytes { buffer in
      guard let base = buffer.baseAddress else { return }
      while offset < buffer.count {
        let written = Darwin.write(STDOUT_FILENO, base + offset, buffer.count - offset)
        if written > 0 {
          offset += written
        } else if written < 0, errno == EINTR || errno == EAGAIN {
          continue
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
