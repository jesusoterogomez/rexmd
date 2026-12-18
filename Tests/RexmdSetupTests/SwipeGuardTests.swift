import Foundation
@testable import RexmdSetup
import Testing

// MARK: Rex's stored setting

@Test func sidebarSwipeReadsRexsStoredValue() {
  #expect(SidebarSwipe(stored: nil) == .swipe)
  #expect(SidebarSwipe(stored: "swipe") == .swipe)
  #expect(SidebarSwipe(stored: "option_swipe") == .optionSwipe)
  #expect(SidebarSwipe(stored: "off") == .off)
  #expect(SidebarSwipe(stored: "sideways") == nil)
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
  for stored in ["option_swipe", "off", "sideways"] {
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

@Test func theRouteIsAppleScriptOnceSetupAddedBothActions() {
  let both = serverActions(["rexmd_find", RexSidebarSwipe.pauseAction, RexSidebarSwipe.restoreAction])
  #expect(swipeSwitchRoute(serverActions: both) == .appleScript)
  // An init.lua from before this version, or one with only half of them: the client action, which shows a notice.
  #expect(swipeSwitchRoute(serverActions: serverActions(["rexmd_find"])) == .clientPerform)
  #expect(swipeSwitchRoute(serverActions: serverActions([RexSidebarSwipe.pauseAction])) == .clientPerform)
  #expect(swipeSwitchRoute(serverActions: Data("nonsense".utf8)) == nil)
}

@Test func theAppleScriptNamesRexByBundleID() {
  let pause = RexSidebarSwipe.appleScriptArguments(.pause)
  #expect(pause == ["-e", #"tell application id "com.superlogical.rex" to perform "rexmd_sidebar_swipe_off""#])
  #expect(RexSidebarSwipe.appleScriptArguments(.restore).last!.hasSuffix(#"perform "rexmd_sidebar_swipe_on""#))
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

/// The processes a runner under test starts, answered from `answers` by program and first argument.
private final class FakeProcesses: @unchecked Sendable {
  private let lock = NSLock()
  private var _runs: [[String]] = []
  private var _logs: [String] = []
  var answers: [String: (Int32?, String)] = [:]
  var rexIsRunning = true

  var runs: [[String]] { lock.withLock { _runs } }
  var logs: [String] { lock.withLock { _logs } }

  func runner() -> RexSidebarSwipeRunner {
    RexSidebarSwipeRunner(
      environment: [:], rexPath: { "/x/rex" }, isRexRunning: { self.rexIsRunning },
      run: { path, arguments in
        let key = "\(URL(fileURLWithPath: path).lastPathComponent) \(arguments.first ?? "")"
        self.lock.withLock { self._runs.append([path] + arguments) }
        return self.answers[key] ?? (0, "")
      },
      log: { message in self.lock.withLock { self._logs.append(message) } })
  }
}

@Test func rexIsNeverLaunchedToSwitch() {
  let processes = FakeProcesses()
  processes.rexIsRunning = false
  let runner = processes.runner()
  #expect(!runner.set(.restore))
  #expect(!runner.set(.pause))
  // Not even `rex`: nothing runs while Rex is not running, and the record stays for later.
  #expect(processes.runs.isEmpty)
  #expect(processes.logs.count == 1)
}

@Test func theRouteIsFoundOnceAndTheSwitchIsSilent() {
  let processes = FakeProcesses()
  processes.answers["rex actions"] = (
    0, String(decoding: serverActions([RexSidebarSwipe.pauseAction, RexSidebarSwipe.restoreAction]), as: UTF8.self)
  )
  let runner = processes.runner()
  #expect(runner.set(.pause))
  #expect(runner.set(.restore))
  #expect(
    processes.runs == [
      ["/x/rex", "actions", "--json"],
      ["/usr/bin/osascript"] + RexSidebarSwipe.appleScriptArguments(.pause),
      ["/usr/bin/osascript"] + RexSidebarSwipe.appleScriptArguments(.restore),
    ])
  #expect(processes.logs.isEmpty)
}

@Test func withoutTheActionsTheClientActionIsUsedAndLoggedOnce() {
  let processes = FakeProcesses()
  processes.answers["rex actions"] = (0, String(decoding: serverActions(["rexmd_find"]), as: UTF8.self))
  processes.answers["rex client"] = (0, String(decoding: clientList, as: UTF8.self))
  let runner = processes.runner()
  #expect(runner.set(.pause))
  #expect(runner.set(.restore))
  #expect(!processes.runs.contains { $0[0] == "/usr/bin/osascript" })
  let performs = processes.runs.filter { $0.count > 3 && $0[1...3] == ["api", "call", "client.perform"] }
  // Both app clients, as the session is not known here, for each switch.
  #expect(performs.count == 4)
  #expect(processes.runs.filter { $0[1] == "actions" }.count == 1)
  #expect(processes.logs.count == 1 && processes.logs[0].contains("rexmd setup"))
}

@Test func aFailedAppleScriptLooksForTheRouteAgain() {
  let processes = FakeProcesses()
  processes.answers["rex actions"] = (
    0, String(decoding: serverActions([RexSidebarSwipe.pauseAction, RexSidebarSwipe.restoreAction]), as: UTF8.self)
  )
  let runner = processes.runner()
  #expect(runner.set(.pause))
  // The block was taken out of init.lua since: the AppleScript fails, and the route is looked for again.
  processes.answers["osascript -e"] = (1, "")
  processes.answers["rex actions"] = (0, String(decoding: serverActions([]), as: UTF8.self))
  processes.answers["rex client"] = (0, String(decoding: clientList, as: UTF8.self))
  #expect(runner.set(.restore))
  #expect(processes.runs.filter { $0[1] == "actions" }.count == 2)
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

@Test func doctorAsksForSetupWhileTheSwitchShowsANotice() {
  let none = SwipeGuardResult(before: nil, step: SwipeGuardStep(change: nil, file: .keep), applied: true, after: nil)
  let noisy = Doctor.swipeGuardLine(stored: "swipe", result: none, enabled: true, route: .clientPerform)
  #expect(noisy.status == .fail && noisy.message.contains("rexmd setup"))
  #expect(Doctor.swipeGuardLine(stored: "swipe", result: none, enabled: true, route: .appleScript).status == .ok)
  // Not acting at all, the route does not matter.
  #expect(Doctor.swipeGuardLine(stored: "off", result: none, enabled: true, route: .clientPerform).status == .ok)
  #expect(Doctor.swipeGuardLine(stored: "swipe", result: none, enabled: false, route: .clientPerform).status == .ok)
}
