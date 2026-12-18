import Foundation
@testable import RexmdSetup
import Testing

// MARK: Rex's stored setting

@Test func sidebarSwipeReadsRexsStoredValue() {
  #expect(SidebarSwipe(stored: nil) == .swipe)
  #expect(SidebarSwipe(stored: "swipe") == .swipe)
  #expect(SidebarSwipe(stored: "option_swipe") == .optionSwipe)
  // What Rex itself writes for option-swipe.
  #expect(SidebarSwipe(stored: "optionSwipe") == .optionSwipe)
  #expect(SidebarSwipe(stored: "off") == .off)
  #expect(SidebarSwipe(stored: "sideways") == nil)
}

@Test func rexsActionStepsTheSettingRoundItsThreeValues() {
  #expect(SidebarSwipe.swipe.next == .optionSwipe)
  #expect(SidebarSwipe.optionSwipe.next == .off)
  #expect(SidebarSwipe.off.next == .swipe)
}

@Test func thePauseStepsFromSwipeThroughOptionSwipeToOff() {
  #expect(sidebarSwipeSteps(from: nil, for: .pause) == [.optionSwipe, .off])
  #expect(sidebarSwipeSteps(from: "swipe", for: .pause) == [.optionSwipe, .off])
  #expect(sidebarSwipeSteps(from: "off", for: .pause) == [])
}

@Test func theRestoreStepsFromOffToSwipe() {
  #expect(sidebarSwipeSteps(from: "off", for: .restore) == [.swipe])
  #expect(sidebarSwipeSteps(from: nil, for: .restore) == [])
  #expect(sidebarSwipeSteps(from: "swipe", for: .restore) == [])
}

@Test func noStepsAreTakenFromASettingTheGuardDidNotMake() {
  // The user's option-swipe stands, whatever the switch, and an unknown value is left alone.
  for stored in ["option_swipe", "optionSwipe", "sideways"] {
    #expect(sidebarSwipeSteps(from: stored, for: .pause) == nil)
    #expect(sidebarSwipeSteps(from: stored, for: .restore) == nil)
  }
}

@Test func noPlanIsLongerThanThreeSteps() {
  for stored in [nil, "swipe", "option_swipe", "optionSwipe", "off", "sideways"] {
    for change in [SwipeSwitch.pause, .restore] {
      #expect((sidebarSwipeSteps(from: stored, for: change)?.count ?? 0) <= RexSidebarSwipe.maxSteps)
    }
  }
  #expect(RexSidebarSwipe.maxSteps == 3)
}

@Test func theGuardOnlyEverPausesToOffAndRestoresToSwipe() {
  // The guard acts only on `swipe`, so restoring is always to `swipe`: no other value can be switched to.
  #expect(SwipeSwitch.pause.value == .off)
  #expect(SwipeSwitch.restore.value == .swipe)
}

@Test func theGuardIsOnUnlessTheEnvironmentTurnsItOff() {
  #expect(swipeGuardEnabled(environment: [:]))
  #expect(swipeGuardEnabled(environment: ["REXMD_SWIPE_GUARD": "1"]))
  for off in ["0", "off", "false", "no", "OFF"] {
    #expect(!swipeGuardEnabled(environment: ["REXMD_SWIPE_GUARD": off]))
  }
}

// MARK: The decision

private let me: Int32 = 100
private let other: Int32 = 200

private func record(owner: Int32, at time: Double?) -> SwipeGuardRecord {
  SwipeGuardRecord(original: "swipe", owner: owner, renewedAt: time)
}

private func step(
  _ event: SwipeGuardEvent, stored: String?, record: SwipeGuardRecord?, now: Double = 1000,
  alive: Set<Int32> = [me, other]
) -> SwipeGuardStep {
  swipeGuardStep(event, stored: stored, record: record, selfPID: me, now: now, isAlive: { alive.contains($0) })
}

@Test func enteringSwitchesTheSwipeOffOnlyFromSwipe() {
  let fresh = record(owner: me, at: 1000)
  #expect(step(.enter, stored: nil, record: nil) == SwipeGuardStep(change: .pause, file: .write(fresh)))
  #expect(step(.enter, stored: "swipe", record: nil) == SwipeGuardStep(change: .pause, file: .write(fresh)))
  // Option-swipe does not clash with a plain swipe, off needs nothing, and an unknown value is left alone.
  for stored in ["option_swipe", "optionSwipe", "off", "sideways"] {
    #expect(step(.enter, stored: stored, record: nil) == SwipeGuardStep(change: nil, file: .keep))
  }
}

@Test func enteringRenewsTheLeaseWithoutACall() {
  #expect(
    step(.enter, stored: "off", record: record(owner: me, at: 998))
      == SwipeGuardStep(change: nil, file: .write(record(owner: me, at: 1000))))
}

@Test func anotherPaneTakesTheRecordOverWithoutACall() {
  // Straight from pane B to pane A: A becomes the owner, so B's leave does not turn the swipe back on under A.
  #expect(
    step(.enter, stored: "off", record: record(owner: other, at: 999))
      == SwipeGuardStep(change: nil, file: .write(record(owner: me, at: 1000))))
  #expect(step(.leave, stored: "off", record: record(owner: me, at: 1000)).change == .restore)
  let underA = swipeGuardStep(
    .leave, stored: "off", record: record(owner: me, at: 1000), selfPID: other, now: 1000, isAlive: { _ in true })
  #expect(underA == SwipeGuardStep(change: nil, file: .keep))
}

@Test func leavingRestoresOnlyForTheOwner() {
  #expect(
    step(.leave, stored: "off", record: record(owner: me, at: 999)) == SwipeGuardStep(change: .restore, file: .delete))
  #expect(
    step(.leave, stored: "off", record: record(owner: other, at: 999)) == SwipeGuardStep(change: nil, file: .keep))
  #expect(step(.leave, stored: "swipe", record: nil) == SwipeGuardStep(change: nil, file: .keep))
}

@Test func aRecordNamingAnotherOriginalStillRestoresToSwipe() {
  let odd = SwipeGuardRecord(original: "option_swipe", owner: me, renewedAt: 999)
  #expect(step(.leave, stored: "off", record: odd) == SwipeGuardStep(change: .restore, file: .delete))
}

@Test func aRecordIsStaleOnceTheUserChangedTheSetting() {
  // The user picked option-swipe while the guard had the swipe off: theirs stands.
  let mine = record(owner: me, at: 999)
  #expect(step(.leave, stored: "option_swipe", record: mine) == SwipeGuardStep(change: nil, file: .delete))
  #expect(step(.leave, stored: "optionSwipe", record: mine) == SwipeGuardStep(change: nil, file: .delete))
  #expect(step(.recover, stored: "option_swipe", record: record(owner: other, at: 0), alive: []).change == nil)
  #expect(step(.enter, stored: "option_swipe", record: mine) == SwipeGuardStep(change: nil, file: .delete))
  // Back on swipe with an old record left: the guard starts again from it.
  #expect(
    step(.enter, stored: "swipe", record: mine)
      == SwipeGuardStep(change: .pause, file: .write(record(owner: me, at: 1000))))
}

@Test func recoveryLeavesALiveFreshLeaseAlone() {
  #expect(step(.recover, stored: "off", record: nil) == SwipeGuardStep(change: nil, file: .keep))
  #expect(
    step(.recover, stored: "off", record: record(owner: other, at: 998)) == SwipeGuardStep(change: nil, file: .keep))
  // Exactly at the lease's length it still holds.
  let atEdge = 1000 - SwipeGuardTiming.leaseSeconds
  #expect(step(.recover, stored: "off", record: record(owner: other, at: atEdge)).change == nil)
}

@Test func recoveryRestoresADeadOwnerAStaleOrMissingLease() {
  let restore = SwipeGuardStep(change: .restore, file: .delete)
  #expect(step(.recover, stored: "off", record: record(owner: other, at: 999), alive: []) == restore)
  #expect(step(.recover, stored: "off", record: record(owner: other, at: 996.5)) == restore)
  #expect(step(.recover, stored: "off", record: record(owner: other, at: nil)) == restore)
  // A lease from the future (the clock went back) is not trusted either.
  #expect(step(.recover, stored: "off", record: record(owner: other, at: 1010)) == restore)
  // At start, a record under this process's own id was left by an earlier process that had the same id.
  #expect(step(.recover, stored: "off", record: record(owner: me, at: 1000)) == restore)
}

@Test func releaseRestoresWhateverTheOwner() {
  #expect(
    step(.release, stored: "off", record: record(owner: other, at: 1000))
      == SwipeGuardStep(change: .restore, file: .delete))
  #expect(step(.release, stored: "off", record: nil) == SwipeGuardStep(change: nil, file: .keep))
}

@Test func nothingChangesWhenTheSettingWasNotSwipe() {
  for stored in ["option_swipe", "off"] {
    for event in [SwipeGuardEvent.enter, .leave, .recover, .release] {
      #expect(step(event, stored: stored, record: nil).change == nil)
    }
  }
}

@Test func aRecordReadsLeniently() throws {
  let full = try JSONDecoder().decode(
    SwipeGuardRecord.self, from: Data(#"{"original":"swipe","owner":7,"renewedAt":12.5}"#.utf8))
  #expect(full == SwipeGuardRecord(original: "swipe", owner: 7, renewedAt: 12.5))
  let bare = try JSONDecoder().decode(SwipeGuardRecord.self, from: Data(#"{"owner":7}"#.utf8))
  #expect(bare == SwipeGuardRecord(original: "swipe", owner: 7, renewedAt: nil))
}

// MARK: Which Rex client

private let clientList = Data(
  #"""
  {"clients":[
    {"client_id":"client:aaa","info":{"kind":"app","label":"mbp"},"session_ids":["session:1","session:2"]},
    {"client_id":"client:bbb","info":{"kind":"app","label":"studio"},"session_ids":["session:3"]},
    {"client_id":"client:ccc","info":{"kind":"cli"}},
    {"client_id":"client:ddd"}
  ]}
  """#.utf8)

@Test func theClientShowingThisPaneIsChosen() {
  #expect(swipeGuardClients(clientList: clientList, session: "session:3", requested: nil) == ["client:bbb"])
  // No session known, or no app client showing it: every app client.
  #expect(swipeGuardClients(clientList: clientList, session: nil, requested: nil) == ["client:aaa", "client:bbb"])
  #expect(
    swipeGuardClients(clientList: clientList, session: "session:9", requested: nil) == ["client:aaa", "client:bbb"])
  // REX_CLIENT, by label or id, wins.
  #expect(swipeGuardClients(clientList: clientList, session: "session:3", requested: "mbp") == ["client:aaa"])
  #expect(swipeGuardClients(clientList: clientList, session: nil, requested: "client:bbb") == ["client:bbb"])
  #expect(swipeGuardClients(clientList: clientList, session: nil, requested: "gone").isEmpty)
  #expect(swipeGuardClients(clientList: Data("nonsense".utf8), session: nil, requested: nil).isEmpty)
}

// MARK: How the switch reaches Rex

private func serverActions(_ names: [String]) -> Data {
  let actions = names.map { #"{"name":"\#($0)","kind":"lua","title":"x"}"# }.joined(separator: ",")
  return Data(#"{"actions":[\#(actions)]}"#.utf8)
}

@Test func rexListsTheBlocksSwipeActionsOnlyWhenBothAreThere() {
  let both = serverActions(["rexmd_find", RexSidebarSwipe.pauseAction, RexSidebarSwipe.restoreAction])
  #expect(rexListsSwipeActions(serverActions: both) == true)
  #expect(rexListsSwipeActions(serverActions: serverActions(["rexmd_find"])) == false)
  #expect(rexListsSwipeActions(serverActions: serverActions([RexSidebarSwipe.pauseAction])) == false)
  #expect(rexListsSwipeActions(serverActions: Data("nonsense".utf8)) == nil)
}

@Test func theAppleScriptRunsRexsOwnSettingActionNamingRexByBundleID() {
  // Rex's built-in action, not the key block's init.lua actions: run through AppleScript with a detached window in
  // front, those open a new window.
  #expect(
    RexSidebarSwipe.appleScriptArguments == [
      "-e", #"tell application id "com.superlogical.rex" to perform "client.setting.interface.window.sidebar_swipe""#,
    ])
}

@Test func theClientActionGoesThroughClientPerform() throws {
  let arguments = RexSidebarSwipe.performArguments(clientID: "client:aaa", change: .pause)
  #expect(Array(arguments.prefix(3)) == ["api", "call", "client.perform"])
  let object = try #require(JSONSerialization.jsonObject(with: Data(arguments[3].utf8)) as? [String: Any])
  #expect(object["client_id"] as? String == "client:aaa")
  #expect(object["action"] as? String == "client.setting.interface.window.sidebar_swipe")
  #expect(object["origin"] as? String == RexSidebarSwipe.origin)
  #expect((object["args"] as? [String: String]) == ["value": "off"])
}

/// Rex as a runner under test sees it: the processes it starts, answered from `answers` by program and first argument,
/// and the stored setting, which each run of the AppleScript steps as `step` says, seen `lateReads` reads later.
private final class FakeProcesses: @unchecked Sendable {
  private let lock = NSLock()
  private var _runs: [[String]] = []
  private var _logs: [String] = []
  private var _stored: String?
  private var pending: String??
  private var pendingReads = 0
  private var _slept = 0.0
  var answers: [String: (Int32?, String)] = [:]
  var rexIsRunning = true
  /// What one run of Rex's setting action makes of the stored value: Rex's own order, written as Rex writes it.
  var step: @Sendable (String?) -> String? = { stored in
    switch SidebarSwipe(stored: stored) {
    case .swipe: "optionSwipe"
    case .optionSwipe: "off"
    case .off: "swipe"
    case nil: stored
    }
  }
  /// How many reads after a step still see the value from before it: Rex writes it a moment later.
  var lateReads = 0

  init(stored: String? = "swipe") { _stored = stored }

  var runs: [[String]] { lock.withLock { _runs } }
  var logs: [String] { lock.withLock { _logs } }
  var stored: String? { lock.withLock { _stored } }
  var slept: Double { lock.withLock { _slept } }
  var scriptRuns: Int { runs.filter { $0[0] == RexSidebarSwipe.osascript }.count }
  var performs: Int { runs.filter { $0.count > 3 && $0[1...3] == ["api", "call", "client.perform"] }.count }

  func read() -> String? {
    lock.withLock {
      if let value = pending {
        if pendingReads == 0 {
          _stored = value
          pending = nil
        } else {
          pendingReads -= 1
        }
      }
      return _stored
    }
  }

  func runner() -> RexSidebarSwipeRunner {
    RexSidebarSwipeRunner(
      environment: [:], rexPath: { "/x/rex" }, isRexRunning: { self.rexIsRunning }, readSetting: { self.read() },
      run: { path, arguments in
        let key = "\(URL(fileURLWithPath: path).lastPathComponent) \(arguments.first ?? "")"
        let answer = self.answers[key] ?? (0, "")
        self.lock.withLock {
          self._runs.append([path] + arguments)
          if path == RexSidebarSwipe.osascript, answer.0 == 0 {
            self.pending = .some(self.step(self.pending ?? self._stored))
            self.pendingReads = self.lateReads
          }
        }
        return answer
      },
      sleep: { seconds in self.lock.withLock { self._slept += seconds } },
      log: { message in self.lock.withLock { self._logs.append(message) } })
  }
}

@Test func rexIsNeverLaunchedToSwitch() {
  let processes = FakeProcesses()
  processes.rexIsRunning = false
  let runner = processes.runner()
  #expect(!runner.set(.restore))
  #expect(!runner.set(.pause))
  // Neither osascript nor `rex`: nothing runs while Rex is not running, and the record stays for later.
  #expect(processes.runs.isEmpty)
  #expect(processes.logs.count == 1)
}

@Test func thePauseStepsRexsActionTwiceAndTheRestoreOnceSilently() {
  for start in ["swipe", nil] {
    let processes = FakeProcesses(stored: start)
    let runner = processes.runner()
    #expect(runner.set(.pause))
    #expect(processes.stored == "off")
    #expect(runner.set(.restore))
    #expect(processes.stored == "swipe")
    // Only AppleScript, with Rex's own action: no `rex`, no init.lua action, nothing logged.
    let script = [RexSidebarSwipe.osascript] + RexSidebarSwipe.appleScriptArguments
    #expect(processes.runs == Array(repeating: script, count: 3))
    #expect(processes.logs.isEmpty)
  }
}

@Test func aSwitchAlreadyMadeRunsNothing() {
  let off = FakeProcesses(stored: "off")
  #expect(off.runner().set(.pause))
  let swipe = FakeProcesses(stored: "swipe")
  #expect(swipe.runner().set(.restore))
  #expect(off.runs.isEmpty && swipe.runs.isEmpty)
}

@Test func aSettingTheGuardDidNotMakeIsNeverStepped() {
  for stored in ["optionSwipe", "option_swipe", "sideways"] {
    let processes = FakeProcesses(stored: stored)
    let runner = processes.runner()
    #expect(!runner.set(.pause))
    #expect(!runner.set(.restore))
    #expect(processes.runs.isEmpty && processes.stored == stored)
  }
}

@Test func aValueRexWritesAMomentLaterIsWaitedFor() {
  let processes = FakeProcesses()
  processes.lateReads = 4
  let runner = processes.runner()
  #expect(runner.set(.pause))
  #expect(processes.scriptRuns == 2 && processes.stored == "off")
  #expect(processes.slept > 0)
  #expect(processes.logs.isEmpty)
}

@Test func aStepRexDoesNotTakeStopsTheSwitch() {
  let processes = FakeProcesses()
  processes.step = { $0 }
  let runner = processes.runner()
  #expect(!runner.set(.pause))
  // One step, then a short wait for the value, and no blind second step that could go past the target.
  #expect(processes.scriptRuns == 1)
  #expect(processes.slept <= SwipeGuardTiming.stepWaitSeconds + 0.001)
  #expect(processes.slept >= SwipeGuardTiming.stepWaitSeconds - 0.05)
  #expect(processes.performs == 0)
  #expect(processes.logs.count == 1)
}

@Test func aValueOffThePlanStopsTheSwitch() {
  // A Rex that steps the other way round: the first step lands on off, not option-swipe, and the guard stops there.
  let processes = FakeProcesses()
  processes.step = { stored in
    switch SidebarSwipe(stored: stored) {
    case .swipe: "off"
    case .off: "optionSwipe"
    default: "swipe"
    }
  }
  let runner = processes.runner()
  #expect(!runner.set(.pause))
  #expect(processes.scriptRuns == 1)
  #expect(processes.logs.count == 1)
}

@Test func aFailedAppleScriptFallsBackToTheClientActionAndLogsOnce() {
  // Automation for Rex denied, say.
  let processes = FakeProcesses()
  processes.answers["osascript -e"] = (1, "")
  processes.answers["rex client"] = (0, String(decoding: clientList, as: UTF8.self))
  let runner = processes.runner()
  #expect(runner.set(.pause))
  #expect(runner.set(.restore))
  // AppleScript is tried once; after that the client action, for both app clients as the session is not known here.
  #expect(processes.scriptRuns == 1)
  #expect(processes.performs == 4)
  #expect(!processes.runs.contains { $0.count > 1 && $0[1] == "actions" })
  #expect(processes.logs.count == 1 && processes.logs[0].contains("Automation"))
}

@Test func aFailedFallbackTriesAppleScriptAgain() {
  let processes = FakeProcesses()
  processes.answers["osascript -e"] = (1, "")
  processes.answers["rex client"] = (0, String(decoding: clientList, as: UTF8.self))
  processes.answers["rex api"] = (1, "")
  let runner = processes.runner()
  #expect(!runner.set(.pause))
  processes.answers["osascript -e"] = nil
  #expect(runner.set(.pause))
  #expect(processes.scriptRuns == 3 && processes.stored == "off")
}

// MARK: The store and the watchdog

/// Rex's setting and the switches made, for a store under test.
private final class FakeRex: @unchecked Sendable {
  private let lock = NSLock()
  private var _stored: String?
  private var _calls: [SwipeSwitch] = []
  var succeeds = true
  /// Whether Rex.app is running. While it is not, a switch fails without reaching it, as `RexSidebarSwipeRunner`'s
  /// does: it never launches Rex. Those attempts are counted apart.
  var running = true
  private(set) var attemptsWhileAway = 0
  var now = 1000.0
  var alive: Set<Int32> = [me, other]

  init(stored: String?) { _stored = stored }

  var stored: String? { lock.withLock { _stored } }
  var calls: [SwipeSwitch] { lock.withLock { _calls } }

  func apply(_ change: SwipeSwitch) -> Bool {
    lock.withLock {
      guard running else {
        attemptsWhileAway += 1
        return false
      }
      _calls.append(change)
      if succeeds { _stored = change.value.rawValue }
      return succeeds
    }
  }

  /// The watchdog over this Rex, as process 300; `sleep` advances the clock, after `onSleep`.
  @discardableResult
  func watchdog(
    _ directory: URL, sleeps: inout [Double], exited: inout Bool, onSleep: (Double) -> Void = { _ in }
  ) -> SwipeGuardResult {
    var slept: [Double] = [], didExit = false
    let result = SwipeWatchdog.run(
      store: store(directory, pid: 300), isRexRunning: { self.running }, now: { self.now },
      sleep: { seconds in
        slept.append(seconds)
        self.now += seconds
        onSleep(self.now)
      }, beforeExit: { didExit = true })
    sleeps = slept
    exited = didExit
    return result
  }

  func store(_ directory: URL, pid: Int32) -> SwipeGuardStore {
    SwipeGuardStore(
      directory: directory, readSetting: { self.stored }, apply: { self.apply($0) }, now: { self.now },
      isAlive: { self.alive.contains($0) }, pid: pid)
  }
}

private func temporaryDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-swipe-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

@Test func twoPanesHandTheSwipeOverThroughTheStateFile() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: nil)
  let paneA = rex.store(directory, pid: me), paneB = rex.store(directory, pid: other)

  _ = paneA.perform(.enter)
  #expect(rex.calls == [.pause])
  #expect(paneA.read() == record(owner: me, at: 1000))
  // B is entered before A notices the pointer left: no call, B owns it, and A's leave leaves it off.
  rex.now = 1001
  _ = paneB.perform(.enter)
  _ = paneA.perform(.leave)
  #expect(rex.calls == [.pause])
  #expect(paneB.read() == record(owner: other, at: 1001))
  _ = paneB.perform(.leave)
  #expect(rex.calls == [.pause, .restore])
  #expect(paneB.read() == nil)
  #expect(rex.stored == "swipe")
}

@Test func aFailedSwitchChangesNoFile() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  let pane = rex.store(directory, pid: me)
  rex.succeeds = false
  let entered = pane.perform(.enter)
  #expect(!entered.applied && pane.read() == nil)
  rex.succeeds = true
  _ = pane.perform(.enter)
  // Rex is gone when the pointer leaves: the record stays for the watchdog, the next start or doctor.
  rex.succeeds = false
  let left = pane.perform(.leave)
  #expect(!left.applied && pane.read() == record(owner: me, at: 1000))
}

@Test func theWatchdogStopsAtOnceWithoutARecord() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  var sleeps: [Double] = [], exited = false
  rex.watchdog(directory, sleeps: &sleeps, exited: &exited)
  #expect(sleeps.isEmpty && exited && rex.calls.isEmpty)
}

@Test func theWatchdogRestoresWhenTheLeaseRunsOut() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  _ = rex.store(directory, pid: me).perform(.enter)
  // The owner is alive but stopped renewing (its pane is frozen, say): one wake a second until the lease is out.
  var sleeps: [Double] = [], exited = false
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited)
  #expect(sleeps == [1, 1, 1, 1])
  #expect(rex.calls == [.pause, .restore] && result.applied && exited)
  #expect(rex.store(directory, pid: me).read() == nil)
}

@Test func theWatchdogKeepsALeaseThatIsRenewed() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  let pane = rex.store(directory, pid: me)
  _ = pane.perform(.enter)
  var sleeps: [Double] = [], exited = false, wakes = 0
  rex.watchdog(directory, sleeps: &sleeps, exited: &exited) { _ in
    wakes += 1
    // The pane renews each second for ten seconds, then the pointer leaves it.
    _ = pane.perform(wakes < 10 ? .enter : .leave)
  }
  #expect(sleeps.count == 10)
  #expect(rex.calls == [.pause, .restore])
}

@Test func theWatchdogStopsWhenRexRunsButCannotBeReached() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  _ = rex.store(directory, pid: me).perform(.enter)
  rex.alive = []
  rex.succeeds = false
  var sleeps: [Double] = [], exited = false
  let failed = rex.watchdog(directory, sleeps: &sleeps, exited: &exited)
  #expect(sleeps.isEmpty && exited && !failed.applied)
  #expect(rex.store(directory, pid: 300).read() != nil)
  // The next start (or doctor) restores it once Rex answers.
  rex.succeeds = true
  _ = rex.store(directory, pid: 400).perform(.recover)
  #expect(rex.stored == "swipe" && rex.store(directory, pid: 400).read() == nil)
}

/// A pause whose owner died with Rex: Rex quit while a pane had the swipe off.
private func pauseLeftByAQuitRex(_ directory: URL) -> FakeRex {
  let rex = FakeRex(stored: "swipe")
  _ = rex.store(directory, pid: me).perform(.enter)
  rex.alive = []
  rex.running = false
  return rex
}

@Test func theWatchdogWaitsForRexToComeBackThenRestores() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = pauseLeftByAQuitRex(directory)
  var sleeps: [Double] = [], exited = false
  // Rex is opened again a minute later.
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited) { now in
    if now >= 1060 { rex.running = true }
  }
  #expect(result.applied && exited)
  #expect(rex.calls == [.pause, .restore] && rex.stored == "swipe")
  #expect(rex.store(directory, pid: me).read() == nil)
  // Only the first try met Rex gone: while waiting it only looks, every few seconds, whether Rex runs.
  #expect(rex.attemptsWhileAway == 1)
  let poll = SwipeGuardTiming.rexPollSeconds
  #expect(poll >= 2 && poll <= 5)
  #expect(sleeps.dropLast().allSatisfy { $0 == poll })
  // Rex gets a moment to start before the switch.
  #expect(sleeps.last == SwipeGuardTiming.rexSettleSeconds)
}

@Test func theWatchdogRetriesWithBackoffWhileRexStarts() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = pauseLeftByAQuitRex(directory)
  rex.succeeds = false
  var sleeps: [Double] = [], exited = false
  // Rex is back at 1060 and answers from 1068 on.
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited) { now in
    if now >= 1060 { rex.running = true }
    if now >= 1068 { rex.succeeds = true }
  }
  #expect(result.applied && exited && rex.stored == "swipe")
  #expect(Array(sleeps.suffix(4)) == [SwipeGuardTiming.rexSettleSeconds, 1, 2, 4])
}

@Test func theWatchdogGivesUpThirtySecondsAfterRexCameBack() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = pauseLeftByAQuitRex(directory)
  rex.succeeds = false
  var sleeps: [Double] = [], exited = false
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited) { now in
    if now >= 1060 { rex.running = true }
  }
  #expect(!result.applied && exited)
  // The record stays for the next start, or doctor.
  #expect(rex.store(directory, pid: me).read() != nil)
  #expect(rex.now - 1060 >= SwipeGuardTiming.rexReconnectSeconds)
  #expect(rex.now - 1060 <= SwipeGuardTiming.rexReconnectSeconds + 8)
  #expect(sleeps.allSatisfy { $0 <= 8 })
}

@Test func theWatchdogGivesUpAfterADayWithoutRex() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = pauseLeftByAQuitRex(directory)
  var sleeps: [Double] = [], exited = false
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited)
  #expect(!result.applied && exited)
  #expect(rex.store(directory, pid: me).read() != nil)
  #expect(SwipeGuardTiming.rexWaitSeconds == 24 * 3600)
  #expect(rex.now - 1000 >= SwipeGuardTiming.rexWaitSeconds)
  #expect(rex.now - 1000 < SwipeGuardTiming.rexWaitSeconds + SwipeGuardTiming.rexPollSeconds + 1)
  // Rex is never launched: no switch reaches it while it is gone, and the waiting costs one look a poll.
  #expect(rex.calls == [.pause])
  #expect(rex.attemptsWhileAway == 2)
}

@Test func theWatchdogWatchesAPauseTakenOverWhenRexComesBack() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = pauseLeftByAQuitRex(directory)
  let pane = rex.store(directory, pid: other)
  rex.alive = [other]
  var sleeps: [Double] = [], exited = false, renewals = 0
  // Rex is back, and a new pane has the pointer before the watchdog switches: it takes the pause over, renews it for a
  // while, then the pointer leaves.
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited) { now in
    guard now >= 1060 else { return }
    rex.running = true
    renewals += 1
    _ = pane.perform(renewals < 5 ? .enter : .leave)
  }
  #expect(exited && result.after == nil)
  #expect(rex.calls == [.pause, .restore])
  #expect(rex.stored == "swipe")
}

@Test func theWatchdogStartsInASessionOfItsOwnAndIsReaped() throws {
  // `yes swipe-watchdog` stands in for rexmd: it runs until stopped, writing to /dev/null.
  let pid = try #require(SwipeWatchdog.spawn(executable: URL(fileURLWithPath: "/usr/bin/yes")))
  #expect(getsid(pid) == pid)
  #expect(getsid(pid) != getsid(0))
  kill(pid, SIGTERM)
  // Reaped by the spawner once it ends: no zombie stays behind.
  var gone = false
  for _ in 0..<100 where !gone {
    usleep(20_000)
    gone = kill(pid, 0) != 0 && errno == ESRCH
  }
  #expect(gone)
}

// MARK: Doctor

@Test func doctorReportsTheGuard() {
  let restored = SwipeGuardResult(
    before: record(owner: other, at: 0), step: SwipeGuardStep(change: .restore, file: .delete), applied: true,
    after: nil)
  let line = Doctor.swipeGuardLine(stored: "swipe", result: restored, enabled: true)
  #expect(line.status == .ok && line.message.contains("back on") && line.message.contains("200"))
  var failed = restored
  failed.applied = false
  failed.after = failed.before
  #expect(Doctor.swipeGuardLine(stored: "off", result: failed, enabled: true).status == .fail)
  let paused = SwipeGuardResult(
    before: record(owner: other, at: 0), step: SwipeGuardStep(change: nil, file: .keep), applied: true,
    after: record(owner: other, at: 0))
  #expect(Doctor.swipeGuardLine(stored: "off", result: paused, enabled: true).message.contains("paused"))
  let none = SwipeGuardResult(before: nil, step: SwipeGuardStep(change: nil, file: .keep), applied: true, after: nil)
  #expect(Doctor.swipeGuardLine(stored: nil, result: none, enabled: true).message.contains("pauses"))
  #expect(Doctor.swipeGuardLine(stored: "option_swipe", result: none, enabled: true).message.contains("option_swipe"))
  #expect(Doctor.swipeGuardLine(stored: "swipe", result: none, enabled: false).message.contains("REXMD_SWIPE_GUARD"))
}

@Test func doctorNeedsNoKeyBlockActionsForAQuietSwitch() {
  let none = SwipeGuardResult(before: nil, step: SwipeGuardStep(change: nil, file: .keep), applied: true, after: nil)
  let line = Doctor.swipeGuardLine(stored: "swipe", result: none, enabled: true)
  #expect(line.status == .ok && !line.message.contains("rexmd setup"))
  #expect(line.message.contains("Automation"))
  // Rex writes option-swipe as `optionSwipe`: not needed, and named as the setting, not left alone as unknown.
  let option = Doctor.swipeGuardLine(stored: "optionSwipe", result: none, enabled: true)
  #expect(option.status == .ok && option.message.contains("not needed"))
}
