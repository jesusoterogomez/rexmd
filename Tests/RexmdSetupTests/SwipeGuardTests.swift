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
  #expect(step(.enter, stored: nil, record: nil) == SwipeGuardStep(set: .off, file: .write(fresh)))
  #expect(step(.enter, stored: "swipe", record: nil) == SwipeGuardStep(set: .off, file: .write(fresh)))
  // Option-swipe does not clash with a plain swipe, off needs nothing, and an unknown value is left alone.
  for stored in ["option_swipe", "off", "sideways"] {
    #expect(step(.enter, stored: stored, record: nil) == SwipeGuardStep(set: nil, file: .keep))
  }
}

@Test func enteringRenewsTheLeaseWithoutACall() {
  #expect(
    step(.enter, stored: "off", record: record(owner: me, at: 998))
      == SwipeGuardStep(set: nil, file: .write(record(owner: me, at: 1000))))
}

@Test func anotherPaneTakesTheRecordOverWithoutACall() {
  // Straight from pane B to pane A: A becomes the owner, so B's leave does not turn the swipe back on under A.
  #expect(
    step(.enter, stored: "off", record: record(owner: other, at: 999))
      == SwipeGuardStep(set: nil, file: .write(record(owner: me, at: 1000))))
  #expect(step(.leave, stored: "off", record: record(owner: me, at: 1000)).set == .swipe)
  let underA = swipeGuardStep(
    .leave, stored: "off", record: record(owner: me, at: 1000), selfPID: other, now: 1000, isAlive: { _ in true })
  #expect(underA == SwipeGuardStep(set: nil, file: .keep))
}

@Test func leavingRestoresOnlyForTheOwner() {
  #expect(step(.leave, stored: "off", record: record(owner: me, at: 999)) == SwipeGuardStep(set: .swipe, file: .delete))
  #expect(step(.leave, stored: "off", record: record(owner: other, at: 999)) == SwipeGuardStep(set: nil, file: .keep))
  #expect(step(.leave, stored: "swipe", record: nil) == SwipeGuardStep(set: nil, file: .keep))
}

@Test func aRecordIsStaleOnceTheUserChangedTheSetting() {
  // The user picked option-swipe while the guard had the swipe off: theirs stands.
  let mine = record(owner: me, at: 999)
  #expect(step(.leave, stored: "option_swipe", record: mine) == SwipeGuardStep(set: nil, file: .delete))
  #expect(step(.recover, stored: "option_swipe", record: record(owner: other, at: 0), alive: []).set == nil)
  #expect(step(.enter, stored: "option_swipe", record: mine) == SwipeGuardStep(set: nil, file: .delete))
  // Back on swipe with an old record left: the guard starts again from it.
  #expect(
    step(.enter, stored: "swipe", record: mine) == SwipeGuardStep(set: .off, file: .write(record(owner: me, at: 1000))))
}

@Test func recoveryLeavesALiveFreshLeaseAlone() {
  #expect(step(.recover, stored: "off", record: nil) == SwipeGuardStep(set: nil, file: .keep))
  #expect(step(.recover, stored: "off", record: record(owner: other, at: 998)) == SwipeGuardStep(set: nil, file: .keep))
  // Exactly at the lease's length it still holds.
  let atEdge = 1000 - SwipeGuardTiming.leaseSeconds
  #expect(step(.recover, stored: "off", record: record(owner: other, at: atEdge)).set == nil)
}

@Test func recoveryRestoresADeadOwnerAStaleOrMissingLease() {
  let restore = SwipeGuardStep(set: .swipe, file: .delete)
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
    step(.release, stored: "off", record: record(owner: other, at: 1000)) == SwipeGuardStep(set: .swipe, file: .delete))
  #expect(step(.release, stored: "off", record: nil) == SwipeGuardStep(set: nil, file: .keep))
}

@Test func nothingChangesWhenTheSettingWasNotSwipe() {
  for stored in ["option_swipe", "off"] {
    for event in [SwipeGuardEvent.enter, .leave, .recover, .release] {
      #expect(step(event, stored: stored, record: nil).set == nil)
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

@Test func theSwitchGoesThroughClientPerform() throws {
  let arguments = RexSidebarSwipe.performArguments(clientID: "client:aaa", value: .off)
  #expect(Array(arguments.prefix(3)) == ["api", "call", "client.perform"])
  let object = try #require(JSONSerialization.jsonObject(with: Data(arguments[3].utf8)) as? [String: Any])
  #expect(object["client_id"] as? String == "client:aaa")
  #expect(object["action"] as? String == "client.setting.interface.window.sidebar_swipe")
  #expect(object["origin"] as? String == RexSidebarSwipe.origin)
  #expect((object["args"] as? [String: String]) == ["value": "off"])
}

// MARK: The store and the watchdog

/// Rex's setting and the calls made to change it, for a store under test.
private final class FakeRex: @unchecked Sendable {
  private let lock = NSLock()
  private var _stored: String?
  private var _calls: [SidebarSwipe] = []
  var succeeds = true
  var now = 1000.0
  var alive: Set<Int32> = [me, other]

  init(stored: String?) { _stored = stored }

  var stored: String? { lock.withLock { _stored } }
  var calls: [SidebarSwipe] { lock.withLock { _calls } }

  func apply(_ value: SidebarSwipe) -> Bool {
    lock.withLock {
      _calls.append(value)
      if succeeds { _stored = value.rawValue }
      return succeeds
    }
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
  #expect(rex.calls == [.off])
  #expect(paneA.read() == record(owner: me, at: 1000))
  // B is entered before A notices the pointer left: no call, B owns it, and A's leave leaves it off.
  rex.now = 1001
  _ = paneB.perform(.enter)
  _ = paneA.perform(.leave)
  #expect(rex.calls == [.off])
  #expect(paneB.read() == record(owner: other, at: 1001))
  _ = paneB.perform(.leave)
  #expect(rex.calls == [.off, .swipe])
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
  var sleeps = 0, exited = false
  _ = SwipeWatchdog.run(
    store: rex.store(directory, pid: 300), sleep: { _ in sleeps += 1 }, beforeExit: { exited = true })
  #expect(sleeps == 0 && exited && rex.calls.isEmpty)
}

@Test func theWatchdogRestoresWhenTheLeaseRunsOut() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  _ = rex.store(directory, pid: me).perform(.enter)
  // The owner is alive but stopped renewing (its pane is frozen, say): one wake a second until the lease is out.
  var sleeps = 0
  let result = SwipeWatchdog.run(
    store: rex.store(directory, pid: 300),
    sleep: { seconds in
      sleeps += 1
      rex.now += seconds
    }, beforeExit: {})
  #expect(sleeps == 4)
  #expect(rex.calls == [.off, .swipe] && result.applied)
  #expect(rex.store(directory, pid: me).read() == nil)
}

@Test func theWatchdogKeepsALeaseThatIsRenewed() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  let pane = rex.store(directory, pid: me)
  _ = pane.perform(.enter)
  var sleeps = 0
  _ = SwipeWatchdog.run(
    store: rex.store(directory, pid: 300),
    sleep: { seconds in
      sleeps += 1
      rex.now += seconds
      // The pane renews each second for ten seconds, then the pointer leaves it.
      _ = pane.perform(sleeps < 10 ? .enter : .leave)
    }, beforeExit: {})
  #expect(sleeps == 10)
  #expect(rex.calls == [.off, .swipe])
}

@Test func theWatchdogRestoresForADeadOwnerAndKeepsTheRecordWhenRexIsGone() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let rex = FakeRex(stored: "swipe")
  _ = rex.store(directory, pid: me).perform(.enter)
  rex.alive = []
  rex.succeeds = false
  var sleeps = 0, exited = false
  let failed = SwipeWatchdog.run(
    store: rex.store(directory, pid: 300), sleep: { _ in sleeps += 1 }, beforeExit: { exited = true })
  #expect(sleeps == 0 && exited && !failed.applied)
  #expect(rex.store(directory, pid: 300).read() != nil)
  // The next start (or doctor) restores it once Rex answers.
  rex.succeeds = true
  _ = rex.store(directory, pid: 400).perform(.recover)
  #expect(rex.stored == "swipe" && rex.store(directory, pid: 400).read() == nil)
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
    before: record(owner: other, at: 0), step: SwipeGuardStep(set: .swipe, file: .delete), applied: true, after: nil)
  let line = Doctor.swipeGuardLine(stored: "swipe", result: restored, enabled: true)
  #expect(line.status == .ok && line.message.contains("back on") && line.message.contains("200"))
  var failed = restored
  failed.applied = false
  failed.after = failed.before
  #expect(Doctor.swipeGuardLine(stored: "off", result: failed, enabled: true).status == .fail)
  let paused = SwipeGuardResult(
    before: record(owner: other, at: 0), step: SwipeGuardStep(set: nil, file: .keep), applied: true,
    after: record(owner: other, at: 0))
  #expect(Doctor.swipeGuardLine(stored: "off", result: paused, enabled: true).message.contains("paused"))
  let none = SwipeGuardResult(before: nil, step: SwipeGuardStep(set: nil, file: .keep), applied: true, after: nil)
  #expect(Doctor.swipeGuardLine(stored: nil, result: none, enabled: true).message.contains("pauses"))
  #expect(Doctor.swipeGuardLine(stored: "option_swipe", result: none, enabled: true).message.contains("option_swipe"))
  #expect(Doctor.swipeGuardLine(stored: "swipe", result: none, enabled: false).message.contains("REXMD_SWIPE_GUARD"))
}
