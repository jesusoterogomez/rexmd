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

@Test func anOptionSwipeLeftByTheGuardsOwnPauseIsSteppedOn() {
  // A pause that stopped midway: the pause finishes in one step, the restore goes round to swipe.
  #expect(sidebarSwipeSteps(from: "optionSwipe", for: .pause, ownsOptionSwipe: true) == [.off])
  #expect(sidebarSwipeSteps(from: "optionSwipe", for: .restore, ownsOptionSwipe: true) == [.off, .swipe])
  // It only covers option-swipe: the rest is as without it.
  #expect(sidebarSwipeSteps(from: "swipe", for: .restore, ownsOptionSwipe: true) == [])
  #expect(sidebarSwipeSteps(from: "sideways", for: .restore, ownsOptionSwipe: true) == nil)
}

@Test func noPlanIsLongerThanThreeSteps() {
  for stored in [nil, "swipe", "option_swipe", "optionSwipe", "off", "sideways"] {
    for change in [SwipeSwitch.pause, .restore] {
      for owns in [false, true] {
        let steps = sidebarSwipeSteps(from: stored, for: change, ownsOptionSwipe: owns)
        #expect((steps?.count ?? 0) <= RexSidebarSwipe.maxSteps)
      }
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
  #expect(!bare.switching)
  let marked = try JSONDecoder().decode(SwipeGuardRecord.self, from: Data(#"{"owner":7,"switching":true}"#.utf8))
  #expect(marked.switching)
  let written = SwipeGuardRecord(original: "swipe", owner: 7, renewedAt: 1, switching: true)
  #expect(try JSONDecoder().decode(SwipeGuardRecord.self, from: JSONEncoder().encode(written)) == written)
}

// MARK: A switch under way

private func marker(owner: Int32, at time: Double?) -> SwipeGuardRecord {
  SwipeGuardRecord(original: "swipe", owner: owner, renewedAt: time, switching: true)
}

@Test func aMarkerOverOptionSwipeIsTheGuardsOwnPauseStoppedMidway() {
  let restore = SwipeGuardStep(change: .restore, file: .delete)
  for stored in ["optionSwipe", "option_swipe"] {
    // The watchdog and the next viewer to start restore it once the owner is gone or its lease ran out.
    #expect(step(.recover, stored: stored, record: marker(owner: other, at: 999), alive: []) == restore)
    #expect(step(.recover, stored: stored, record: marker(owner: other, at: 990)) == restore)
    #expect(step(.recover, stored: stored, record: marker(owner: me, at: 1000)) == restore)
    #expect(
      step(.recover, stored: stored, record: marker(owner: other, at: 999))
        == SwipeGuardStep(change: nil, file: .keep))
    // Its owner restores it on leaving, and anyone on uninstall.
    #expect(step(.leave, stored: stored, record: marker(owner: me, at: 999)) == restore)
    #expect(step(.release, stored: stored, record: marker(owner: other, at: 999)) == restore)
    // Over a target again, the pause is finished.
    #expect(
      step(.enter, stored: stored, record: marker(owner: me, at: 999))
        == SwipeGuardStep(change: .pause, file: .write(record(owner: me, at: 1000))))
  }
}

@Test func aMarkerOverSwipeWaitsOutItsLeaseForAStepStillToLand() {
  let keep = SwipeGuardStep(change: nil, file: .keep)
  #expect(step(.leave, stored: "swipe", record: marker(owner: me, at: 999)) == keep)
  #expect(step(.recover, stored: "swipe", record: marker(owner: other, at: 999)) == keep)
  // Run out, or its owner gone: dropped, with nothing to switch.
  #expect(
    step(.recover, stored: "swipe", record: marker(owner: other, at: 990))
      == SwipeGuardStep(change: nil, file: .delete))
  #expect(
    step(.recover, stored: "swipe", record: marker(owner: other, at: 999), alive: [])
      == SwipeGuardStep(change: nil, file: .delete))
  // Over a target, the pause is tried again.
  #expect(step(.enter, stored: "swipe", record: marker(owner: me, at: 999)).change == .pause)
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

@Test func theAppleScriptChecksForADetachedWindowThenRunsRexsOwnSettingAction() {
  let arguments = RexSidebarSwipe.appleScriptArguments
  #expect(arguments.count % 2 == 0)
  #expect(stride(from: 0, to: arguments.count, by: 2).allSatisfy { arguments[$0] == "-e" })
  let script = stride(from: 1, to: arguments.count, by: 2).map { arguments[$0] }.joined(separator: "\n")
  #expect(
    script == """
      tell application id "com.superlogical.rex"
      if (get current session) is missing value then return "detached"
      perform "client.setting.interface.window.sidebar_swipe"
      return "ok"
      end tell
      """)
}

@Test func theScriptsAnswerIsRead() {
  #expect(swipeScriptResult(status: 0, output: "ok\n") == .performed)
  #expect(swipeScriptResult(status: 0, output: "detached\n") == .detached)
  #expect(swipeScriptResult(status: 0, output: " detached ") == .detached)
  // An error (Automation denied, Rex gone), a script past its time, or an answer it does not give: not performed.
  #expect(swipeScriptResult(status: 1, output: "") == .failed)
  #expect(swipeScriptResult(status: 1, output: "ok") == .failed)
  #expect(swipeScriptResult(status: nil, output: "") == .failed)
  #expect(swipeScriptResult(status: 0, output: "") == .failed)
  #expect(swipeScriptResult(status: 0, output: "missing value") == .failed)
}

@Test func aRestoreDeferredForAMinuteFallsBack() {
  #expect(!detachedRestoreFallsBack(deferredSince: 1000, now: 1000))
  #expect(!detachedRestoreFallsBack(deferredSince: 1000, now: 1059.9))
  #expect(detachedRestoreFallsBack(deferredSince: 1000, now: 1000 + SwipeGuardTiming.detachedRestoreFallbackSeconds))
  #expect(SwipeGuardTiming.detachedRestoreFallbackSeconds == 60)
  // A clock set back does not count as waited.
  #expect(!detachedRestoreFallsBack(deferredSince: 1000, now: 900))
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
  /// A detached window is in front: the script answers so and performs nothing. `detachedAfterSteps` makes it so
  /// once that many steps were performed.
  var detached = false
  var detachedAfterSteps: Int?
  private(set) var steps = 0
  var now = 1000.0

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
        return self.lock.withLock {
          self._runs.append([path] + arguments)
          guard path == RexSidebarSwipe.osascript else {
            let answer = self.answers[key] ?? (0, "")
            // The client action sets the value it is given.
            if answer.0 == 0, arguments.starts(with: ["api", "call", "client.perform"]), arguments.count > 3,
              let request = try? JSONSerialization.jsonObject(with: Data(arguments[3].utf8)) as? [String: Any],
              let value = (request["args"] as? [String: String])?["value"]
            {
              self._stored = value
            }
            return answer
          }
          if let answer = self.answers[key] { return answer }
          if self.detached || self.detachedAfterSteps.map({ self.steps >= $0 }) == true { return (0, "detached\n") }
          self.steps += 1
          self.pending = .some(self.step(self.pending ?? self._stored))
          self.pendingReads = self.lateReads
          return (0, "ok\n")
        }
      },
      sleep: { seconds in self.lock.withLock { self._slept += seconds } }, now: { self.now },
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

@Test func aValueLaterThanUsualIsStillWaitedForBeforeDeciding() {
  // Written 0.8 s after the action: past the usual 0.3 s, within the 1.5 s the guard reads for.
  #expect(SwipeGuardTiming.stepWaitSeconds == 1.5)
  let processes = FakeProcesses()
  processes.lateReads = Int(0.8 / SwipeGuardTiming.stepPollSeconds)
  #expect(processes.runner().set(.pause))
  #expect(processes.scriptRuns == 2 && processes.stored == "off")
  #expect(processes.logs.isEmpty)
}

@Test func aStepRexDoesNotTakeFromSwipeStopsTheSwitch() {
  let processes = FakeProcesses()
  processes.step = { $0 }
  let runner = processes.runner()
  #expect(!runner.set(.pause))
  // One step, then the wait for the value, and no blind second step that could go past the target.
  #expect(processes.scriptRuns == 1)
  #expect(processes.slept <= SwipeGuardTiming.stepWaitSeconds + 0.001)
  #expect(processes.slept >= SwipeGuardTiming.stepWaitSeconds - 0.05)
  #expect(processes.performs == 0)
  #expect(processes.logs.count == 1)
}

/// Counts calls across `@Sendable` closures.
private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  /// The count before this call.
  func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
}

@Test func aPauseStalledOnOptionSwipeIsFinishedNotLeftThere() {
  // Rex ignores the second run: option-swipe, which the guard caused, is stepped on to off with a third.
  let processes = FakeProcesses()
  let runs = Counter()
  processes.step = { stored in
    let run = runs.next()
    if run == 1 { return stored }
    switch SidebarSwipe(stored: stored) {
    case .swipe: return "optionSwipe"
    case .optionSwipe: return "off"
    default: return "swipe"
    }
  }
  #expect(processes.runner().set(.pause))
  #expect(processes.scriptRuns == 3 && processes.stored == "off")
}

@Test func aPauseThatCannotGetPastOptionSwipeStopsAfterThreeRuns() {
  // Left on option-swipe: the store's marker has the watchdog or the next start restore it.
  let processes = FakeProcesses()
  processes.step = { stored in SidebarSwipe(stored: stored) == .swipe ? "optionSwipe" : stored }
  #expect(!processes.runner().set(.pause))
  #expect(processes.scriptRuns == RexSidebarSwipe.maxSteps && processes.stored == "optionSwipe")
}

@Test func theRestoreOfAnOptionSwipeTheGuardLeftGoesRoundToSwipe() {
  let processes = FakeProcesses(stored: "optionSwipe")
  #expect(!processes.runner().set(.restore))
  #expect(processes.runs.isEmpty)
  #expect(processes.runner().set(.restore, ownsOptionSwipe: true))
  #expect(processes.scriptRuns == 2 && processes.stored == "swipe")
}

@Test func aRexSteppingTheOtherWayRoundStillGetsThere() {
  // Swipe, off, option-swipe: the pause lands on off at once, and the restore goes through option-swipe it made.
  let processes = FakeProcesses()
  processes.step = { stored in
    switch SidebarSwipe(stored: stored) {
    case .swipe: "off"
    case .off: "optionSwipe"
    default: "swipe"
    }
  }
  let runner = processes.runner()
  #expect(runner.set(.pause))
  #expect(processes.scriptRuns == 1 && processes.stored == "off")
  #expect(runner.set(.restore))
  #expect(processes.scriptRuns == 3 && processes.stored == "swipe")
}

@Test func aPauseThatFallsBackToSwipeStops() {
  // A Rex that goes back from option-swipe to swipe: the user's own setting again, and the pause stops there.
  let processes = FakeProcesses()
  processes.step = { stored in SidebarSwipe(stored: stored) == .swipe ? "optionSwipe" : "swipe" }
  #expect(!processes.runner().set(.pause))
  #expect(processes.scriptRuns == 2 && processes.stored == "swipe")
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

// MARK: A detached window in front

@Test func aPauseWithADetachedWindowInFrontIsSkippedSilently() {
  // A detached window has no sidebar: nothing to pause, and nothing is performed.
  let processes = FakeProcesses()
  processes.detached = true
  let runner = processes.runner()
  #expect(runner.make(.pause) == .deferred(moved: false))
  #expect(processes.steps == 0 && processes.stored == "swipe" && processes.performs == 0)
  #expect(processes.logs.isEmpty)
  // The pointer renews the ask each second: the answer is kept for a moment rather than asked each time.
  processes.now += SwipeGuardTiming.detachedPauseBackoffSeconds - 0.5
  #expect(runner.make(.pause) == .deferred(moved: false))
  #expect(processes.scriptRuns == 1)
  processes.now += 1
  processes.detached = false
  #expect(runner.make(.pause) == .made)
  #expect(processes.stored == "off")
}

@Test func aRestoreWithADetachedWindowInFrontWaitsForAMainWindow() {
  let processes = FakeProcesses(stored: "off")
  processes.detached = true
  let runner = processes.runner()
  #expect(runner.make(.restore) == .deferred(moved: false))
  processes.now += 30
  #expect(runner.make(.restore) == .deferred(moved: false))
  #expect(processes.steps == 0 && processes.stored == "off" && processes.performs == 0)
  // A main window in front again: restored through AppleScript.
  processes.detached = false
  processes.now += 1
  #expect(runner.make(.restore) == .made)
  #expect(processes.stored == "swipe" && processes.performs == 0)
}

@Test func aRestoreDeferredForAMinuteGoesThroughTheClientAction() {
  // The client action shows a notice but opens nothing, so it needs no check.
  let processes = FakeProcesses(stored: "off")
  processes.detached = true
  processes.answers["rex client"] = (0, String(decoding: clientList, as: UTF8.self))
  let runner = processes.runner()
  #expect(runner.make(.restore) == .deferred(moved: false))
  processes.now += SwipeGuardTiming.detachedRestoreFallbackSeconds
  #expect(runner.make(.restore) == .made)
  #expect(processes.steps == 0 && processes.performs == 2 && processes.stored == "swipe")
  // Only for that restore: the next switch checks the window again.
  #expect(runner.make(.pause) == .deferred(moved: false))
  #expect(processes.performs == 2)
}

@Test func aSwitchThatMeetsADetachedWindowMidwayStopsAndSaysItMoved() {
  // The second step finds a detached window in front: no perform, and option-swipe is left for the marker.
  let processes = FakeProcesses()
  processes.detachedAfterSteps = 1
  #expect(processes.runner().make(.pause) == .deferred(moved: true))
  #expect(processes.steps == 1 && processes.stored == "optionSwipe")
}

@Test func theClientRouteNeedsNoWindowCheck() {
  let processes = FakeProcesses(stored: "off")
  processes.answers["osascript -e"] = (1, "")
  processes.answers["rex client"] = (0, String(decoding: clientList, as: UTF8.self))
  let runner = processes.runner()
  #expect(runner.make(.restore) == .made)
  #expect(runner.make(.pause) == .made)
  // AppleScript was tried once, failed, and the client action is not asked about windows.
  #expect(processes.scriptRuns == 1 && processes.performs == 4)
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
  /// A pause stops midway, on option-swipe, as a runner whose steps Rex stopped taking leaves it.
  var stopsMidway = false
  /// Whether each switch was told the option-swipe it may find is the guard's own.
  private(set) var owned: [Bool] = []
  /// The record on disk as each switch began.
  private(set) var recordsAtSwitch: [SwipeGuardRecord?] = []

  init(stored: String?) { _stored = stored }

  var stored: String? {
    get { lock.withLock { _stored } }
    set { lock.withLock { _stored = newValue } }
  }
  var calls: [SwipeSwitch] { lock.withLock { _calls } }

  /// A detached window is in front: switches are deferred, a pause after its first step when `stopsMidway`.
  var detached = false

  func apply(_ change: SwipeSwitch, ownsOptionSwipe: Bool, record: SwipeGuardRecord?) -> SwipeSwitchOutcome {
    lock.withLock {
      guard running else {
        attemptsWhileAway += 1
        return .failed
      }
      _calls.append(change)
      owned.append(ownsOptionSwipe)
      recordsAtSwitch.append(record)
      if stopsMidway, change == .pause {
        _stored = "optionSwipe"
        return detached ? .deferred(moved: true) : .failed
      }
      if detached { return .deferred(moved: false) }
      if succeeds { _stored = change.value.rawValue }
      return succeeds ? .made : .failed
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
    let reader = SwipeGuardStore(directory: directory, readSetting: { nil }, apply: { _, _ in .failed })
    return SwipeGuardStore(
      directory: directory, readSetting: { self.stored },
      apply: { self.apply($0, ownsOptionSwipe: $1, record: reader.read()) }, now: { self.now },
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

@Test func theIntentIsRecordedBeforeEachSwitch() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  let pane = rex.store(directory, pid: me)
  _ = pane.perform(.enter)
  #expect(pane.read() == record(owner: me, at: 1000))
  _ = pane.perform(.leave)
  #expect(rex.recordsAtSwitch == [marker(owner: me, at: 1000), marker(owner: me, at: 1000)])
  #expect(rex.owned == [false, false])
}

@Test func aFailedSwitchLeavesItsMarker() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  let pane = rex.store(directory, pid: me)
  rex.succeeds = false
  let entered = pane.perform(.enter)
  // Nothing moved, but a step could still land: the marker stays, with its lease.
  #expect(!entered.applied && pane.read() == marker(owner: me, at: 1000) && entered.after == pane.read())
  rex.succeeds = true
  _ = pane.perform(.enter)
  #expect(pane.read() == record(owner: me, at: 1000))
  // Rex is gone when the pointer leaves: the record stays, marked, for the watchdog, the next start or doctor.
  rex.succeeds = false
  let left = pane.perform(.leave)
  #expect(!left.applied && pane.read() == marker(owner: me, at: 1000))
}

@Test func aPauseStoppedMidwayIsRestoredByTheWatchdogNotLeftOnOptionSwipe() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  rex.stopsMidway = true
  let entered = rex.store(directory, pid: me).perform(.enter)
  #expect(!entered.applied && rex.stored == "optionSwipe")
  rex.stopsMidway = false
  // The owner stops renewing: once the lease is out the watchdog restores it as its own, round to swipe.
  var sleeps: [Double] = [], exited = false
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited)
  #expect(result.applied && exited)
  #expect(rex.calls == [.pause, .restore] && rex.owned == [false, true])
  #expect(rex.stored == "swipe" && rex.store(directory, pid: me).read() == nil)
}

@Test func aPauseStoppedMidwayIsRestoredByTheNextStart() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  rex.stopsMidway = true
  _ = rex.store(directory, pid: me).perform(.enter)
  rex.stopsMidway = false
  // The viewer was killed with it: the next viewer to start, or doctor, restores it.
  rex.alive = [other]
  let recovered = rex.store(directory, pid: other).perform(.recover)
  #expect(recovered.step.change == .restore && recovered.applied)
  #expect(rex.owned.last == true && rex.stored == "swipe")
}

@Test func aPauseStoppedMidwayIsFinishedWhenThePointerStays() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  let pane = rex.store(directory, pid: me)
  rex.stopsMidway = true
  _ = pane.perform(.enter)
  rex.stopsMidway = false
  // The renewal a second later finishes the pause from the option-swipe the guard left.
  rex.now = 1001
  let renewed = pane.perform(.enter)
  #expect(renewed.applied && rex.calls == [.pause, .pause] && rex.owned == [false, true])
  #expect(rex.stored == "off" && pane.read() == record(owner: me, at: 1001))
}

@Test func aMarkerWhoseStepNeverLandedIsDroppedWithoutASwitch() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  rex.succeeds = false
  _ = rex.store(directory, pid: me).perform(.enter)
  var sleeps: [Double] = [], exited = false
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited)
  #expect(exited && result.after == nil && rex.calls == [.pause])
  #expect(rex.stored == "swipe")
}

@Test func aUserOptionSwipeWithoutAMarkerIsLeftAlone() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  _ = rex.store(directory, pid: me).perform(.enter)
  // The user picks option-swipe while the guard has the swipe off: theirs stands.
  rex.stored = "optionSwipe"
  rex.alive = [other]
  let recovered = rex.store(directory, pid: other).perform(.recover)
  #expect(recovered.step.change == nil && rex.stored == "optionSwipe" && recovered.after == nil)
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

// MARK: The store and the watchdog with a detached window in front

@Test func aPauseSkippedForADetachedWindowLeavesNoRecord() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  rex.detached = true
  let pane = rex.store(directory, pid: me)
  let entered = pane.perform(.enter)
  #expect(entered.deferred && !entered.applied && entered.after == nil)
  #expect(pane.read() == nil && rex.stored == "swipe")
}

@Test func aRestoreDeferredForADetachedWindowKeepsTheRecord() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  let pane = rex.store(directory, pid: me)
  _ = pane.perform(.enter)
  // The user brings a detached window to the front: the pointer leaves the main window's pane.
  rex.detached = true
  let left = pane.perform(.leave)
  #expect(left.deferred && !left.applied)
  #expect(pane.read() == record(owner: me, at: 1000) && rex.stored == "off")
  // Back in a main window, the retry restores it.
  rex.detached = false
  let retried = pane.perform(.leave)
  #expect(retried.applied && !retried.deferred && rex.stored == "swipe" && pane.read() == nil)
}

@Test func aPauseThatMeetsADetachedWindowMidwayKeepsItsMarker() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  rex.detached = true
  rex.stopsMidway = true
  let pane = rex.store(directory, pid: me)
  let entered = pane.perform(.enter)
  #expect(entered.deferred && rex.stored == "optionSwipe")
  #expect(pane.read() == marker(owner: me, at: 1000) && entered.after == marker(owner: me, at: 1000))
}

@Test func theWatchdogWaitsWithASlowPollWhileADetachedWindowIsInFront() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  _ = rex.store(directory, pid: me).perform(.enter)
  rex.alive = []
  rex.detached = true
  var sleeps: [Double] = [], exited = false
  // A main window comes back to the front 20 seconds later.
  let result = rex.watchdog(directory, sleeps: &sleeps, exited: &exited) { now in
    if now >= 1020 { rex.detached = false }
  }
  #expect(result.applied && exited && rex.stored == "swipe")
  #expect(rex.store(directory, pid: me).read() == nil)
  #expect(sleeps.dropLast().allSatisfy { $0 == SwipeGuardTiming.detachedPollSeconds })
  #expect(SwipeGuardTiming.detachedPollSeconds >= 2 && SwipeGuardTiming.detachedPollSeconds <= 5)
  #expect(rex.calls.count >= 2 && rex.calls.dropFirst().allSatisfy { $0 == .restore })
}

@Test func theWatchdogKeepsLookingWhileDeferred() {
  var plan = SwipeWatchdogPlan()
  let deferred = SwipeGuardResult(
    before: record(owner: other, at: 0), step: SwipeGuardStep(change: .restore, file: .delete), applied: false,
    after: record(owner: other, at: 0), deferred: true)
  for minute in 0..<5 {
    #expect(
      plan.next(after: deferred, rexIsRunning: true, now: 1000 + Double(minute) * 60)
        == .check(SwipeGuardTiming.detachedPollSeconds))
  }
}

@Test func startupRecoveryDefersForADetachedWindowToo() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  _ = rex.store(directory, pid: me).perform(.enter)
  rex.alive = [other]
  rex.detached = true
  let recovered = rex.store(directory, pid: other).perform(.recover)
  #expect(recovered.step.change == .restore && recovered.deferred && !recovered.applied)
  #expect(rex.store(directory, pid: other).read() == record(owner: me, at: 1000) && rex.stored == "off")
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
  var deferred = failed
  deferred.deferred = true
  let waiting = Doctor.swipeGuardLine(stored: "off", result: deferred, enabled: true)
  #expect(waiting.status == .ok && waiting.message.contains("detached"))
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
