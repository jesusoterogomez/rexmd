import CShm
import Darwin
import Foundation
import RexmdTerminal
import os

/// The controlling terminal: raw input mode and the viewer's modes on the way in, both undone on the way out, whole
/// writes to standard output, and the shared memory to unlink on exit.
///
/// Usable from any thread, so a signal handled off the main thread can restore the terminal while the main thread is
/// busy. Writes run in order on a writer queue, so the caller never waits for the terminal: Rex stops reading while it
/// takes in tiles, and a frame written on the main thread then waited 10-27 ms for it (1 frame in 50 while paging
/// through large.md). One lock covers every write and another every shared memory object made and recorded, and
/// leaving takes both and keeps them: the leave sequence never lands inside a frame, and no object is made after the
/// ledger is taken for unlinking.
final class TerminalSession: Sendable {
  private struct State: Sendable {
    var original: termios?
    var sharedMemory = SharedMemoryLedger()
    var isLeaving = false
    /// Writes queued and not finished yet.
    var writesInFlight = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  /// Held while writing; held to the end once leaving.
  private let terminalLock = NSLock()
  /// Held while making and recording a shared memory object; held to the end once leaving.
  private let sharingLock = NSLock()
  private let writer = DispatchQueue(label: "rexmd.terminal-writer", qos: .userInteractive)
  /// Tile objects made ahead (`shareTile`).
  let tilePool = SharedTilePool()
  /// How long leaving waits for a write in progress before it exits without the leave sequence.
  static let leaveWaitSeconds = 2.0
  /// Run once by the first `leaveAndExit`, before anything else; held while they run, so a second caller (SIGHUP and
  /// the end of input as a pane closes) waits for them rather than exiting under them.
  private let leaveHooks = OSAllocatedUnfairLock(initialState: [@Sendable () -> Void]())
  private let leaveHooksLock = NSLock()

  /// Runs `hook` on the way out, before the terminal is restored. It must not take long.
  func onLeave(_ hook: @escaping @Sendable () -> Void) {
    leaveHooks.withLock { $0.append(hook) }
  }

  private var isLeaving: Bool { state.withLock { $0.isLeaving } }

  /// Raw input (no echo, no line buffering, Ctrl-C as a byte rather than a signal), then `TerminalModes.enter`.
  ///
  /// First installs the crash handler (`rexmd_crash_install`, CShm), for the calling thread's alternate signal stack
  /// call it on the main thread: a trap or a crash then unlinks the shared memory, writes `TerminalModes.leave` and
  /// restores the input mode before the process ends as a crash.
  func enter() {
    let leave = Array(TerminalModes.leave.utf8)
    leave.withUnsafeBufferPointer { bytes in
      bytes.withMemoryRebound(to: CChar.self) { _ = rexmd_crash_install($0.baseAddress, $0.count) }
    }
    var attributes = termios()
    if tcgetattr(STDIN_FILENO, &attributes) == 0 {
      let original = attributes
      state.withLock { $0.original = original }
      rexmd_crash_set_termios(&attributes)
      cfmakeraw(&attributes)
      tcsetattr(STDIN_FILENO, TCSANOW, &attributes)
    }
    write(TerminalModes.enter)
  }

  /// Queues all of `text` for writing, after every write queued before it, and returns at once. Nothing is written
  /// once leaving has begun.
  func write(_ text: String) {
    guard !text.isEmpty, !isLeaving else { return }
    state.withLock { $0.writesInFlight += 1 }
    writer.async { [self] in
      terminalLock.lock()
      if !isLeaving { Self.writeAll(text) }
      terminalLock.unlock()
      state.withLock { $0.writesInFlight -= 1 }
    }
  }

  /// Whether a write is queued or under way: the terminal has not taken everything written yet.
  var isWriting: Bool { state.withLock { $0.writesInFlight > 0 } }

  /// Makes a shared memory object with `makeSharedTile` and records it for unlinking on exit, as one step that leaving
  /// cannot cut in two; unlinks recorded objects too old to have been read. Returns nil, making nothing, once leaving
  /// has begun, and nil when the object could not be made (logged by `makeSharedTile`).
  func share(widthPx: Int, heightPx: Int, at t: Double, fill: (UnsafeMutableRawPointer) -> Void) -> String? {
    record(at: t) { makeSharedTile(widthPx: widthPx, heightPx: heightPx, fill: fill) }
  }

  /// Like `share`, for a tile whose empty parts are the four-byte pixel `background`: the object comes from `tilePool`
  /// when one is ready, made ahead and already filled with `background`, and is made here otherwise. `fill` is told
  /// which (true for filled), writes the pixels, and takes over the mapping, which it may keep reading and unmaps with
  /// `releaseSharedObject`; it must not write to it once `fill` returns, as the terminal reads it from then on.
  func shareTile(
    widthPx: Int, heightPx: Int, background: UInt32, at t: Double, fill: (SharedObject, Bool) -> Void
  ) -> String? {
    record(at: t) {
      let bytes = max(1, widthPx * heightPx * 4)
      if let object = tilePool.take(SharedTilePool.Kind(bytes: bytes, pattern: background)) {
        fill(object, true)
        return object.name
      }
      guard let object = makeSharedObject(bytes: bytes) else { return nil }
      fill(object, false)
      return object.name
    }
  }

  /// Runs `make` and records the object it returns, with the lock held, as `share` says.
  private func record(at t: Double, make: () -> String?) -> String? {
    guard !isLeaving else { return nil }
    sharingLock.lock()
    defer { sharingLock.unlock() }
    guard !isLeaving, let name = make() else { return nil }
    for expired in state.withLock({ $0.sharedMemory.record(name, at: t) }) { unlinkSharedTile(expired) }
    return name
  }

  /// Begins leaving: from now on nothing is written or made, and queued writes are dropped. Waits up to `wait` seconds
  /// for a write and a `share` in progress and then keeps both locks, never giving them back, and closes `tilePool`.
  /// Returns the objects to unlink (those handed to the terminal and those the pool made ahead) and whether the write
  /// lock was had, which it is unless a write has hung, as on a terminal that stopped reading; nil when leaving had
  /// already begun.
  func beginLeaving(wait: Double) -> (names: [String], hasLock: Bool)? {
    let alreadyLeaving = state.withLock { state -> Bool in
      defer { state.isLeaving = true }
      return state.isLeaving
    }
    guard !alreadyLeaving else { return nil }
    let deadline = Date(timeIntervalSinceNow: wait)
    let hasLock = terminalLock.lock(before: deadline)
    _ = sharingLock.lock(before: deadline)
    let made = tilePool.close(wait: wait)
    return (state.withLock { $0.sharedMemory.takeAll() } + made, hasLock)
  }

  /// Unlinks the shared memory the terminal may not have read, writes `TerminalModes.leave` (which also deletes every
  /// image), restores the input mode from before `enter`, and exits with status 0. The shared memory goes first, so a
  /// terminal that never takes the leave sequence cannot keep it alive. The leave sequence is written only with the
  /// lock held, so never inside a frame: a write hung for `leaveWaitSeconds` means exiting without it, and the leave
  /// write itself gives up after `leaveWaitSeconds`. A second caller waits for the first to exit.
  ///
  /// It ends with `_exit`, not `exit`: it may run on the signal queue while the main thread is in AppKit or TextKit
  /// code, which atexit handlers and static destructors running beside it could crash. Nothing needs flushing, as
  /// every write goes through `write(2)`.
  func leaveAndExit() -> Never {
    leaveHooksLock.lock()
    let hooks = leaveHooks.withLock { hooks in
      defer { hooks = [] }
      return hooks
    }
    for hook in hooks { hook() }
    leaveHooksLock.unlock()
    guard let leaving = beginLeaving(wait: Self.leaveWaitSeconds) else {
      while true { pause() }
    }
    for name in leaving.names { unlinkSharedTile(name) }
    rexmd_crash_forget_all_shm()
    if leaving.hasLock { Self.writeAll(TerminalModes.leave, within: Self.leaveWaitSeconds) }
    if var original = state.withLock({ $0.original }) {
      tcsetattr(STDIN_FILENO, TCSANOW, &original)
    }
    _exit(0)
  }

  /// Writes `text` to standard output for at most `seconds`, without blocking past that on a terminal that stopped
  /// reading: standard output is non-blocking meanwhile, and its flags are restored after, since the shell shares them.
  private static func writeAll(_ text: String, within seconds: Double) {
    let flags = fcntl(STDOUT_FILENO, F_GETFL)
    guard flags >= 0, fcntl(STDOUT_FILENO, F_SETFL, flags | O_NONBLOCK) == 0 else { return }
    defer { _ = fcntl(STDOUT_FILENO, F_SETFL, flags) }
    let deadline = monotonicSeconds() + seconds
    var bytes = Array(text.utf8)
    var offset = 0
    bytes.withUnsafeMutableBytes { buffer in
      guard let base = buffer.baseAddress else { return }
      while offset < buffer.count {
        let written = Darwin.write(STDOUT_FILENO, base + offset, buffer.count - offset)
        if written > 0 {
          offset += written
          continue
        }
        guard written < 0, errno == EINTR || errno == EAGAIN else { return }
        let left = deadline - monotonicSeconds()
        guard left > 0 else { return }
        var ready = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
        _ = poll(&ready, 1, Int32(min(left, 0.1) * 1000) + 1)
      }
    }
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
