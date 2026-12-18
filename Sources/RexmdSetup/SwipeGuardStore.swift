import AppKit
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
  /// The switch was not made because a detached window is in front: a pause is skipped (no sidebar there), a restore
  /// waits for a main window.
  public var deferred: Bool

  public init(
    before: SwipeGuardRecord?, step: SwipeGuardStep, applied: Bool, after: SwipeGuardRecord?, deferred: Bool = false
  ) {
    self.before = before
    self.step = step
    self.applied = applied
    self.after = after
    self.deferred = deferred
  }
}

/// The guard's shared record, `swipe-guard.json` in `directory`, and the one place that acts on events: under an
/// exclusive `flock` on `swipe-guard.lock`, it reads the record and Rex's setting, decides (`swipeGuardStep`), marks
/// the record `switching` before a switch, switches Rex, and writes the record atomically. A switch that fails leaves
/// the marked record, so a pause stopped midway on `option_swipe` is restored as the guard's own. Holding the lock
/// across the switch keeps two panes, the watchdog and doctor from reading a half-made change. Blocking: never call it
/// on the main thread.
public final class SwipeGuardStore: Sendable {
  public let directory: URL
  let readSetting: @Sendable () -> String?
  let apply: @Sendable (SwipeSwitch, Bool) -> SwipeSwitchOutcome
  let now: @Sendable () -> Double
  let isAlive: @Sendable (Int32) -> Bool
  /// The process acting, which owns the pauses it starts.
  public let pid: Int32

  /// `readSetting` reads Rex's stored setting; `apply` switches it, told whether an `option_swipe` it finds is the
  /// guard's own (the record was marked `switching`), and says what came of it; `now` is seconds since 1970, `pid`
  /// is the process acting.
  public init(
    directory: URL, readSetting: @escaping @Sendable () -> String?,
    apply: @escaping @Sendable (SwipeSwitch, Bool) -> SwipeSwitchOutcome,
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
      let result = SwipeGuardResult(
        before: nil, step: SwipeGuardStep(change: nil, file: .keep), applied: true, after: nil)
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
    var applied = true
    var deferred = false
    var after = before
    if let change = step.change {
      // The intent goes on disk before the first step, so a switch that stops midway is known as the guard's own.
      var intent = before ?? SwipeGuardRecord(original: SidebarSwipe.swipe.rawValue, owner: pid, renewedAt: now())
      if case .write(let record) = step.file { intent = record }
      if write(intent.marked()) {
        after = intent.marked()
        switch apply(change, before?.switching == true) {
        case .made:
          break
        case .failed:
          applied = false
        case .deferred(let moved):
          applied = false
          deferred = true
          // Nothing performed: the record is put back as it was. A step performed keeps the marker, as any switch
          // stopped midway.
          if !moved {
            if let before { _ = write(before) } else { try? manager.removeItem(at: stateFile) }
            after = before
          }
        }
      } else {
        applied = false
      }
    }
    if applied {
      switch step.file {
      case .keep: break
      case .write(let record):
        // When this fails after a pause, the marked record stays, which holds the pause as well.
        if write(record) { after = record }
      case .delete:
        try? manager.removeItem(at: stateFile)
        after = nil
      }
    }
    let result = SwipeGuardResult(before: before, step: step, applied: applied, after: after, deferred: deferred)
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
  /// The store in `paths`' support directory, switching Rex as `RexSidebarSwipeRunner` does, with at most `timeout`
  /// seconds a process. Problems go to `log`, each kind once.
  public static func system(
    paths: SupportPaths = .current, environment: [String: String], timeout: Double = 2,
    log: @escaping @Sendable (String) -> Void
  ) -> SwipeGuardStore {
    let runner = RexSidebarSwipeRunner(
      environment: environment, rexPath: { systemRexPath(paths: paths, environment: environment) },
      isRexRunning: rexIsRunning, readSetting: rexSidebarSwipeSetting, run: { runProcess($0, $1, timeout: timeout) },
      sleep: { Thread.sleep(forTimeInterval: $0) }, log: log)
    return SwipeGuardStore(
      directory: paths.directory, readSetting: rexSidebarSwipeSetting,
      apply: { runner.make($0, ownsOptionSwipe: $1) })
  }
}

/// Whether a recovery (a viewer's start, doctor) left a pause for the watchdog: its restore was deferred for a
/// detached window in front, and the watchdog waits for a main window.
public func swipeGuardRecoveryNeedsWatchdog(_ result: SwipeGuardResult) -> Bool {
  result.deferred && result.after != nil
}

/// The `rex` to run: the one setup recorded, else the first on `PATH`.
func systemRexPath(paths: SupportPaths, environment: [String: String]) -> String? {
  let config = (try? Config.load(from: paths.configFile)) ?? nil
  return OpenCommand.rexPath(config: config, searchPath: environment["PATH"])
}

/// Whether Rex.app is running. The guard never switches while it is not: `tell application` would launch it.
public func rexIsRunning() -> Bool {
  !NSRunningApplication.runningApplications(withBundleIdentifier: RexSidebarSwipe.bundleID).isEmpty
}

/// Makes the guard's switches, and the one place the route is chosen. First through AppleScript, which runs Rex's own
/// setting action with no notice: as it takes no value there, each run steps the setting on, and the runner reads
/// Rex's stored value after each run until it is the switch's (`sidebarSwipeSteps`). Each run first checks that no
/// detached window is in front, where a `perform` opens windows and panes (see `make`). When AppleScript cannot reach
/// Rex (Automation denied, say), it falls back to `client.perform`, for the clients `swipeGuardClients` picks, which
/// makes Rex show a notice (logged once), and keeps that route for the process until it fails too. Nothing runs, not
/// even `rex`, while Rex.app is not running: `tell application` would launch it.
final class RexSidebarSwipeRunner: Sendable {
  let environment: [String: String]
  let rexPath: @Sendable () -> String?
  let isRexRunning: @Sendable () -> Bool
  /// Rex's stored setting, read fresh; nil when the key is missing.
  let readSetting: @Sendable () -> String?
  /// Runs a program with arguments: its exit status (nil when it could not start or ran past its time) and output.
  let run: @Sendable (String, [String]) -> (status: Int32?, output: String)
  /// Waits that many seconds.
  let sleep: @Sendable (Double) -> Void
  /// Seconds since 1970.
  let now: @Sendable () -> Double
  let log: @Sendable (String) -> Void
  private struct State {
    var route = SwipeSwitchRoute.appleScript
    var clients: [String]?
    var logged: Set<String> = []
    /// Until when a pause skipped for a detached window is skipped without asking Rex again.
    var pauseSkippedUntil: Double?
    /// Since when a restore has been deferred for a detached window.
    var restoreDeferredSince: Double?
  }
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(
    environment: [String: String], rexPath: @escaping @Sendable () -> String?,
    isRexRunning: @escaping @Sendable () -> Bool, readSetting: @escaping @Sendable () -> String?,
    run: @escaping @Sendable (String, [String]) -> (status: Int32?, output: String),
    sleep: @escaping @Sendable (Double) -> Void,
    now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 }, log: @escaping @Sendable (String) -> Void
  ) {
    self.environment = environment
    self.rexPath = rexPath
    self.isRexRunning = isRexRunning
    self.readSetting = readSetting
    self.run = run
    self.sleep = sleep
    self.now = now
    self.log = log
  }

  /// Makes `change`; whether Rex's setting is now the switch's.
  func set(_ change: SwipeSwitch, ownsOptionSwipe: Bool = false) -> Bool {
    make(change, ownsOptionSwipe: ownsOptionSwipe) == .made
  }

  /// Makes `change`. `ownsOptionSwipe`: an `option_swipe` found now was left by the guard's own pause, which stopped
  /// midway. With a detached window in front nothing is performed through AppleScript: a pause is skipped, as there is
  /// no sidebar there (the answer kept for `detachedPauseBackoffSeconds`), and a restore is deferred, until it has
  /// waited `detachedRestoreFallbackSeconds`; then that restore goes through the client action, which opens nothing.
  func make(_ change: SwipeSwitch, ownsOptionSwipe: Bool = false) -> SwipeSwitchOutcome {
    guard isRexRunning() else {
      logOnce("Rex is not running; its sidebar swipe is switched once it is")
      return .failed
    }
    if state.withLock({ $0.route }) == .appleScript {
      let time = now()
      if change == .pause, let until = state.withLock({ $0.pauseSkippedUntil }), time < until {
        return .deferred(moved: false)
      }
      switch stepThroughAppleScript(change, ownsOptionSwipe: ownsOptionSwipe) {
      case .reached:
        state.withLock {
          $0.pauseSkippedUntil = nil
          $0.restoreDeferredSince = nil
        }
        return .made
      case .stopped(let reason):
        logOnce("Rex's sidebar swipe was not switched to \(change.value.rawValue): \(reason)")
        return .failed
      case .detached(let moved):
        guard change == .restore else {
          state.withLock { $0.pauseSkippedUntil = time + SwipeGuardTiming.detachedPauseBackoffSeconds }
          return .deferred(moved: moved)
        }
        let since = state.withLock { state in
          let since = state.restoreDeferredSince ?? time
          state.restoreDeferredSince = since
          return since
        }
        guard detachedRestoreFallsBack(deferredSince: since, now: time) else { return .deferred(moved: moved) }
        logOnce(
          "a detached Rex window has been in front for a minute with the sidebar swipe paused: restored through "
            + "Rex's client action, which shows a notice")
      case .scriptFailed:
        state.withLock { $0.route = .clientPerform }
        logOnce(
          "AppleScript could not reach Rex (is rexmd's terminal allowed to control Rex in System Settings, Privacy & "
            + "Security, Automation?), so Rex shows a notice at each switch of its sidebar swipe")
      }
    }
    guard let rex = rexPath() else {
      logOnce("rex not found; Rex's sidebar swipe is left as it is")
      return .failed
    }
    if performThroughClient(change, rex: rex) {
      state.withLock { $0.restoreDeferredSince = nil }
      return .made
    }
    // The next switch tries AppleScript again.
    state.withLock {
      $0.route = .appleScript
      $0.clients = nil
    }
    logOnce("Rex's sidebar swipe could not be switched")
    return .failed
  }

  private enum StepOutcome {
    case reached
    /// Stopped short of the switch's value, for that reason; nothing more is run.
    case stopped(String)
    /// A detached window is in front: not performed, after `moved` steps that were (whether there were any).
    case detached(moved: Bool)
    /// AppleScript did not run Rex's action.
    case scriptFailed
  }

  /// Runs Rex's action through AppleScript, from a stored value `sidebarSwipeSteps` allows, until the value is the
  /// switch's, reading it after each run, at most `maxSteps` runs. A run whose value does not move within
  /// `stepWaitSeconds` stops it while the value is the user's own `swipe` or `off`: stepping on blind could go past
  /// them. On `option_swipe`, which only the guard's own steps (or a marked pause) lead to, it runs again instead, so
  /// it is not left there; when it still is, the marked record has the guard restore it later. A value that goes back
  /// to `swipe` during a pause stops it too.
  private func stepThroughAppleScript(_ change: SwipeSwitch, ownsOptionSwipe: Bool) -> StepOutcome {
    let stored = readSetting()
    guard sidebarSwipeSteps(from: stored, for: change, ownsOptionSwipe: ownsOptionSwipe) != nil,
      var current = SidebarSwipe(stored: stored)
    else {
      return .stopped("it is \"\(stored ?? "")\", which the guard does not switch from")
    }
    let target = change.value
    var runs = 0
    while current != target {
      guard runs < RexSidebarSwipe.maxSteps else {
        return .stopped("it is still \(current.rawValue) after \(runs) runs of Rex's action")
      }
      // Every run checks for a detached window first, in the same script: never a perform while one is in front.
      let (status, output) = run(RexSidebarSwipe.osascript, RexSidebarSwipe.appleScriptArguments)
      switch swipeScriptResult(status: status, output: output) {
      case .performed: runs += 1
      case .detached: return .detached(moved: runs > 0)
      case .failed: return .scriptFailed
      }
      let (changed, raw) = awaitChange(from: current)
      if !changed {
        if current == .optionSwipe { continue }
        return .stopped(
          "it stayed \(current.rawValue) for \(SwipeGuardTiming.stepWaitSeconds) s after Rex's action")
      }
      guard let value = SidebarSwipe(stored: raw), !(change == .pause && value == .swipe) else {
        return .stopped("Rex's action made it \"\(raw ?? "")\"; left there")
      }
      current = value
    }
    return .reached
  }

  /// Reads the stored value until it is no longer `previous`, for up to `stepWaitSeconds`: whether it changed, and the
  /// last value read.
  private func awaitChange(from previous: SidebarSwipe?) -> (changed: Bool, raw: String?) {
    let interval = SwipeGuardTiming.stepPollSeconds
    let reads = Int((SwipeGuardTiming.stepWaitSeconds / interval).rounded())
    var raw = readSetting()
    var waited = 0
    while SidebarSwipe(stored: raw) == previous, waited < reads {
      sleep(interval)
      waited += 1
      raw = readSetting()
    }
    return (SidebarSwipe(stored: raw) != previous, raw)
  }

  /// `client.perform` with the switch's value, for each client to ask.
  private func performThroughClient(_ change: SwipeSwitch, rex: String) -> Bool {
    let clients = state.withLock { $0.clients } ?? findClients(rex)
    guard !clients.isEmpty else { return false }
    let succeeded = clients.allSatisfy {
      run(rex, RexSidebarSwipe.performArguments(clientID: $0, change: change)).status == 0
    }
    state.withLock { $0.clients = succeeded ? clients : nil }
    return succeeded
  }

  /// The clients to ask: `REX_CLIENT`'s, else those showing this pane's session (`REX_SESSION`, else the session of
  /// `REX_BLOCK`'s block, asked only when there are several app clients), else every app client.
  private func findClients(_ rex: String) -> [String] {
    let (status, output) = run(rex, ["client", "list", "--json"])
    guard status == 0 else { return [] }
    let list = Data(output.utf8)
    let requested = environment["REX_CLIENT"].flatMap { $0.isEmpty ? nil : $0 }
    let all = swipeGuardClients(clientList: list, session: nil, requested: requested)
    guard requested == nil, all.count > 1 else { return all }
    var session = environment["REX_SESSION"].flatMap { $0.isEmpty ? nil : $0 }
    if session == nil, environment["REX_BLOCK"] != nil {
      let (status, block) = run(rex, ["block", "inspect", "--json"])
      if status == 0, let object = try? JSONSerialization.jsonObject(with: Data(block.utf8)) as? [String: Any] {
        session = object["session_id"] as? String
      }
    }
    return swipeGuardClients(clientList: list, session: session, requested: nil)
  }

  private func logOnce(_ message: String) {
    let first = state.withLock { $0.logged.insert(message).inserted }
    if first { log(message) }
  }
}

// MARK: The watchdog

/// `rexmd swipe-watchdog`: a small process, detached from the pane, that ends a pause its owner can no longer end (a
/// pane killed outright, a viewer frozen). One runs at a time, held by `swipe-watchdog.lock`. It wakes once every
/// `SwipeGuardTiming.watchdogSeconds`; when the owner is gone or its lease has run out it turns the swipe back on,
/// deletes the record and exits. It exits as soon as there is no record. When Rex has quit with the swipe off, it
/// stays, only looking every few seconds whether Rex runs again (never launching it), and switches once Rex is back
/// (`SwipeWatchdogPlan`). When Rex runs but cannot be reached, or after a day without Rex, it exits and leaves the
/// record for the next viewer to start, or `rexmd doctor`.
public enum SwipeWatchdog {
  /// The hidden subcommand that runs it.
  public static let command = "swipe-watchdog"

  /// The loop: `isRexRunning` tells whether Rex.app runs, `now` is seconds since 1970, `sleep` waits that many
  /// seconds; `beforeExit` runs, with the store's lock still held, once the
  /// watchdog has decided to stop, so it can let go of its own lock before a viewer could look for it. Returns the
  /// last result.
  @discardableResult
  public static func run(
    store: SwipeGuardStore, interval: Double = SwipeGuardTiming.watchdogSeconds, isRexRunning: () -> Bool,
    now: () -> Double, sleep: (Double) -> Void, beforeExit: () -> Void
  ) -> SwipeGuardResult {
    var plan = SwipeWatchdogPlan(interval: interval)
    while true {
      var next = SwipeWatchdogPlan.Next.stop
      let result = store.perform(.recover) { result in
        next = plan.next(after: result, rexIsRunning: isRexRunning(), now: now())
        if next == .stop { beforeExit() }
      }
      switch next {
      case .stop:
        return result
      case .check(let seconds):
        sleep(seconds)
      case .waitForRex:
        // Only looks whether Rex runs: no switch, nothing that could launch it. Past the wait's end, the next
        // `recover` fails as Rex is still gone, and the plan stops.
        while !isRexRunning(), !plan.hasWaitedLongEnough(now: now()) { sleep(SwipeGuardTiming.rexPollSeconds) }
        if isRexRunning() {
          plan.rexCameBack(now: now())
          sleep(SwipeGuardTiming.rexSettleSeconds)
        }
      }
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
    let result = run(
      store: store, isRexRunning: rexIsRunning, now: { Date().timeIntervalSince1970 },
      sleep: { Thread.sleep(forTimeInterval: $0) }, beforeExit: { close(lock) })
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
