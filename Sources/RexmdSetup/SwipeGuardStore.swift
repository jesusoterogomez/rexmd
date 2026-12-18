import Darwin
import Foundation
import os

/// One event's run through the store: the record before, the decision, whether its switch succeeded (true when there
/// was none), and the record after.
public struct SwipeGuardResult: Equatable, Sendable {
  public var before: SwipeGuardRecord?
  public var step: SwipeGuardStep
  public var applied: Bool
  public var after: SwipeGuardRecord?

  public init(before: SwipeGuardRecord?, step: SwipeGuardStep, applied: Bool, after: SwipeGuardRecord?) {
    self.before = before
    self.step = step
    self.applied = applied
    self.after = after
  }
}

/// The guard's shared record, `swipe-guard.json` in `directory`, and the one place that acts on events: under an
/// exclusive `flock` on `swipe-guard.lock`, it reads the record and Rex's setting, decides (`swipeGuardStep`),
/// switches Rex, and writes the record atomically. Holding the lock across the switch keeps two panes, the watchdog and
/// doctor from reading a half-made change. Blocking: never call it on the main thread.
public final class SwipeGuardStore: Sendable {
  public let directory: URL
  let readSetting: @Sendable () -> String?
  let apply: @Sendable (SidebarSwipe) -> Bool
  let now: @Sendable () -> Double
  let isAlive: @Sendable (Int32) -> Bool
  /// The process acting, which owns the pauses it starts.
  public let pid: Int32

  /// `readSetting` reads Rex's stored setting, `apply` switches it (returning whether it did), `now` is seconds since
  /// 1970, `pid` is the process acting.
  public init(
    directory: URL, readSetting: @escaping @Sendable () -> String?,
    apply: @escaping @Sendable (SidebarSwipe) -> Bool,
    now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
    isAlive: @escaping @Sendable (Int32) -> Bool = isProcessAlive, pid: Int32 = getpid()
  ) {
    self.directory = directory
    self.readSetting = readSetting
    self.apply = apply
    self.now = now
    self.isAlive = isAlive
    self.pid = pid
  }

  public var stateFile: URL { directory.appendingPathComponent("swipe-guard.json") }
  var lockFile: URL { directory.appendingPathComponent("swipe-guard.lock") }
  var watchdogLockFile: URL { directory.appendingPathComponent("swipe-watchdog.lock") }

  /// The record on disk, nil for none. One that cannot be read counts as left by a process that is gone.
  public func read() -> SwipeGuardRecord? {
    guard let data = try? Data(contentsOf: stateFile) else { return nil }
    return (try? JSONDecoder().decode(SwipeGuardRecord.self, from: data))
      ?? SwipeGuardRecord(original: SidebarSwipe.swipe.rawValue, owner: 0, renewedAt: nil)
  }

  /// Acts on `event`, and calls `whileLocked` with the result before the lock is let go. Without the support
  /// directory only `enter` does anything (and makes it).
  @discardableResult
  public func perform(
    _ event: SwipeGuardEvent, whileLocked: (SwipeGuardResult) -> Void = { _ in }
  ) -> SwipeGuardResult {
    let manager = FileManager.default
    if event != .enter, !manager.fileExists(atPath: directory.path) {
      let result = SwipeGuardResult(before: nil, step: SwipeGuardStep(set: nil, file: .keep), applied: true, after: nil)
      whileLocked(result)
      return result
    }
    try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let lock = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    if lock >= 0 { flock(lock, LOCK_EX) }
    defer {
      if lock >= 0 {
        flock(lock, LOCK_UN)
        close(lock)
      }
    }
    let before = read()
    let step = swipeGuardStep(
      event, stored: readSetting(), record: before, selfPID: pid, now: now(), isAlive: isAlive)
    var applied = step.set.map(apply) ?? true
    var after = before
    if applied {
      switch step.file {
      case .keep: break
      case .write(let record):
        if write(record) {
          after = record
        } else if step.set != nil {
          // Switched off with no record to switch it back by: undone at once.
          _ = apply(SidebarSwipe(rawValue: record.original) ?? .swipe)
          applied = false
        }
      case .delete:
        try? manager.removeItem(at: stateFile)
        after = nil
      }
    }
    let result = SwipeGuardResult(before: before, step: step, applied: applied, after: after)
    whileLocked(result)
    return result
  }

  private func write(_ record: SwipeGuardRecord) -> Bool {
    guard let data = try? JSONEncoder().encode(record) else { return false }
    return (try? data.write(to: stateFile, options: .atomic)) != nil
  }

  /// Whether a watchdog holds its lock.
  public func watchdogIsRunning() -> Bool {
    let fd = open(watchdogLockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return true }
    flock(fd, LOCK_UN)
    return false
  }

  /// Takes the watchdog's lock for this process, returning the descriptor that holds it (closing it lets go); nil
  /// when another watchdog has it.
  public func takeWatchdogLock() -> Int32? {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fd = open(watchdogLockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return nil }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      return nil
    }
    return fd
  }
}

extension SwipeGuardStore {
  /// The store in `paths`' support directory, switching Rex through `rex` (the one setup recorded, else the first on
  /// `PATH`) with at most `timeout` seconds a call. Failures go to `log`, the first one only.
  public static func system(
    paths: SupportPaths = .current, environment: [String: String], timeout: Double = 2,
    log: @escaping @Sendable (String) -> Void
  ) -> SwipeGuardStore {
    let runner = RexSidebarSwipeRunner(
      environment: environment,
      rexPath: {
        let config = (try? Config.load(from: paths.configFile)) ?? nil
        return OpenCommand.rexPath(config: config, searchPath: environment["PATH"])
      }, timeout: timeout, log: log)
    return SwipeGuardStore(
      directory: paths.directory, readSetting: rexSidebarSwipeSetting, apply: { runner.set($0) })
  }
}

/// Switches Rex's sidebar swipe through `rex api call client.perform`, for the clients `swipeGuardClients` picks. The
/// clients are found once and found again after a failed call (Rex restarted, say).
final class RexSidebarSwipeRunner: Sendable {
  let environment: [String: String]
  let rexPath: @Sendable () -> String?
  let timeout: Double
  let log: @Sendable (String) -> Void
  private struct State {
    var clients: [String]?
    var hasLogged = false
  }
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(
    environment: [String: String], rexPath: @escaping @Sendable () -> String?, timeout: Double,
    log: @escaping @Sendable (String) -> Void
  ) {
    self.environment = environment
    self.rexPath = rexPath
    self.timeout = timeout
    self.log = log
  }

  func set(_ value: SidebarSwipe) -> Bool {
    guard let rex = rexPath() else {
      fail("rex not found; Rex's sidebar swipe is left as it is")
      return false
    }
    for attempt in 0..<2 {
      let cached = attempt == 0 ? state.withLock { $0.clients } : nil
      let clients = cached ?? findClients(rex)
      guard !clients.isEmpty else {
        fail("no Rex app client found; Rex's sidebar swipe is left as it is")
        return false
      }
      let succeeded = clients.allSatisfy {
        runRex(rex, RexSidebarSwipe.performArguments(clientID: $0, value: value), timeout: timeout).status == 0
      }
      state.withLock { $0.clients = succeeded ? clients : nil }
      if succeeded { return true }
      if cached == nil { break }
    }
    fail("rex could not switch Rex's sidebar swipe to \(value.rawValue)")
    return false
  }

  /// The clients to ask: `REX_CLIENT`'s, else those showing this pane's session (`REX_SESSION`, else the session of
  /// `REX_BLOCK`'s block, asked only when there are several app clients), else every app client.
  private func findClients(_ rex: String) -> [String] {
    let (status, output) = runRex(rex, ["client", "list", "--json"], timeout: timeout)
    guard status == 0 else { return [] }
    let list = Data(output.utf8)
    let requested = environment["REX_CLIENT"].flatMap { $0.isEmpty ? nil : $0 }
    let all = swipeGuardClients(clientList: list, session: nil, requested: requested)
    guard requested == nil, all.count > 1 else { return all }
    var session = environment["REX_SESSION"].flatMap { $0.isEmpty ? nil : $0 }
    if session == nil, environment["REX_BLOCK"] != nil {
      let (status, block) = runRex(rex, ["block", "inspect", "--json"], timeout: timeout)
      if status == 0, let object = try? JSONSerialization.jsonObject(with: Data(block.utf8)) as? [String: Any] {
        session = object["session_id"] as? String
      }
    }
    return swipeGuardClients(clientList: list, session: session, requested: nil)
  }

  private func fail(_ message: String) {
    let first = state.withLock { state -> Bool in
      defer { state.hasLogged = true }
      return !state.hasLogged
    }
    if first { log(message) }
  }
}

// MARK: The watchdog

/// `rexmd swipe-watchdog`: a small process, detached from the pane, that ends a pause its owner can no longer end (a
/// pane killed outright, a viewer frozen). One runs at a time, held by `swipe-watchdog.lock`. It wakes once every
/// `SwipeGuardTiming.watchdogSeconds`; when the owner is gone or its lease has run out it turns the swipe back on,
/// deletes the record and exits. It exits as soon as there is no record, and also when Rex cannot be reached, leaving
/// the record for the next viewer to start, or `rexmd doctor`.
public enum SwipeWatchdog {
  /// The hidden subcommand that runs it.
  public static let command = "swipe-watchdog"

  /// The loop: `sleep` waits that many seconds; `beforeExit` runs, with the store's lock still held, once the
  /// watchdog has decided to stop, so it can let go of its own lock before a viewer could look for it. Returns the
  /// last result.
  @discardableResult
  public static func run(
    store: SwipeGuardStore, interval: Double = SwipeGuardTiming.watchdogSeconds, sleep: (Double) -> Void,
    beforeExit: () -> Void
  ) -> SwipeGuardResult {
    while true {
      var stops = false
      let result = store.perform(.recover) { result in
        stops = result.after == nil || !result.applied
        if stops { beforeExit() }
      }
      if stops { return result }
      sleep(interval)
    }
  }

  /// The process's body. Ignores SIGHUP and SIGINT, which the pane's closing sends.
  public static func main(paths: SupportPaths, environment: [String: String]) -> Int32 {
    signal(SIGHUP, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    let log: @Sendable (String) -> Void = { message in
      let time = ISO8601DateFormatter().string(from: Date())
      appendLogLine("\(time) [\(getpid())] swipe watchdog: \(message)", to: paths.log)
    }
    let store = SwipeGuardStore.system(paths: paths, environment: environment, log: log)
    guard let lock = store.takeWatchdogLock() else { return 0 }
    let result = run(store: store, sleep: { Thread.sleep(forTimeInterval: $0) }, beforeExit: { close(lock) })
    if !result.applied {
      log("Rex's sidebar swipe is still off; the next rexmd to start, or rexmd doctor, turns it back on")
    }
    return 0
  }

  /// Starts a watchdog unless one is running. Call it with the store's lock held (from `perform`'s `whileLocked`), so a
  /// watchdog about to stop has let go of its lock first.
  public static func ensureRunning(store: SwipeGuardStore, executable: URL, log: @Sendable (String) -> Void) {
    guard !store.watchdogIsRunning() else { return }
    if spawn(executable: executable) == nil { log("could not start the swipe watchdog") }
  }

  /// Starts `executable swipe-watchdog` in a session of its own, with no open files but /dev/null as standard input,
  /// output and error, so closing the pane (its process group, its terminal) does not reach it. Reaped when it ends.
  static func spawn(executable: URL) -> pid_t? {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
    posix_spawnattr_setflags(&attributes, Int16(flags))
    // The viewer ignores SIGINT, SIGTERM and SIGHUP (it handles them through dispatch sources); an ignored signal
    // stays ignored across exec, so the watchdog gets the defaults back, and no blocked signals.
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for signal in [SIGINT, SIGTERM, SIGHUP] { sigaddset(&defaults, signal) }
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    var mask = sigset_t()
    sigemptyset(&mask)
    posix_spawnattr_setsigmask(&attributes, &mask)
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    let arguments = [executable.path, command].map { strdup($0) } + [nil]
    defer { for argument in arguments { free(argument) } }
    var pid: pid_t = 0
    guard posix_spawn(&pid, executable.path, &actions, &attributes, arguments, environ) == 0 else { return nil }
    let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
    exit.setEventHandler {
      var status: Int32 = 0
      waitpid(pid, &status, 0)
      exit.cancel()
    }
    exit.resume()
    return pid
  }
}
