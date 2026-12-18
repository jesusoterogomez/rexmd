import Foundation

// The swipe guard: Rex's "Sidebar Swipe Gesture" (a two-finger sideways swipe shows or hides its sidebar) is acted on
// by Rex before rexmd sees the gesture, so sideways scrolling in a rexmd pane would toggle the sidebar. While the
// pointer is over a diagram or a code block that scrolls sideways in a rexmd pane, or over a pane showing the diagram
// viewer, the guard turns the gesture off, and turns it back on when the pointer leaves. It acts only when the user's
// setting is plain `swipe`.
//
// Several rexmd panes share one record, `swipe-guard.json` in the support directory: the user's setting before the
// guard turned it off, the pane (process id) that owns the pause, and when that pane last confirmed the pointer was
// still over it (a lease). Only the owner turns the swipe back on, so moving from one pane straight to another keeps it
// off. A lease older than `SwipeGuardTiming.leaseSeconds`, or an owner that is gone, means the pause is over: the
// watchdog (`rexmd swipe-watchdog`), the next viewer to start and `rexmd doctor` turn the swipe back on.

/// Rex's sidebar swipe setting, as `client.setting.interface.window.sidebar_swipe` takes it. Rex stores it in its
/// preferences (`Workspace.sidebarSwipe`) as `swipe`, `optionSwipe` or `off`.
public enum SidebarSwipe: String, Sendable, Equatable {
  case swipe
  case optionSwipe = "option_swipe"
  case off

  /// The setting Rex has stored: a missing key is Rex's default, `swipe`; option-swipe is read as Rex writes it,
  /// `optionSwipe`, or as its action takes it; a value rexmd does not know is nil.
  public init?(stored: String?) {
    guard let stored else {
      self = .swipe
      return
    }
    if stored == "optionSwipe" {
      self = .optionSwipe
      return
    }
    self.init(rawValue: stored)
  }

  /// The setting after one run of Rex's action with no value, as AppleScript runs it: Rex steps round its three
  /// values in this order.
  public var next: SidebarSwipe {
    switch self {
    case .swipe: .optionSwipe
    case .optionSwipe: .off
    case .off: .swipe
    }
  }
}

/// The settings Rex passes through, one per run of its action, to make `change` from the stored setting (`stored`,
/// nil for none), the last being the switch's own; empty when it is made already. Nil when the guard must not step
/// from there: a pause starts only from `swipe` and a restore only from `off`, so the user's own option-swipe, or a
/// value rexmd does not know, is never stepped over. `ownsOptionSwipe` says an `option_swipe` found is the guard's
/// own (a pause that stopped midway, under a marked record): then either switch steps on from it. Never longer than
/// `RexSidebarSwipe.maxSteps`.
public func sidebarSwipeSteps(
  from stored: String?, for change: SwipeSwitch, ownsOptionSwipe: Bool = false
) -> [SidebarSwipe]? {
  guard let current = SidebarSwipe(stored: stored) else { return nil }
  let target = change.value
  if current == target { return [] }
  guard current == (change == .pause ? .swipe : .off) || (ownsOptionSwipe && current == .optionSwipe) else {
    return nil
  }
  var steps = [current.next]
  while steps.last != target, steps.count < RexSidebarSwipe.maxSteps { steps.append(steps.last!.next) }
  return steps.last == target ? steps : nil
}

/// The only two switches the guard makes. It acts only while Rex's setting is `swipe`, so it pauses to `off` and
/// restores to `swipe`, never to anything else.
public enum SwipeSwitch: Equatable, Sendable {
  case pause
  case restore

  /// The setting it switches Rex to.
  public var value: SidebarSwipe {
    switch self {
    case .pause: .off
    case .restore: .swipe
    }
  }
}

/// The guard's timings, in seconds.
public enum SwipeGuardTiming {
  /// How long a pause holds without its owner confirming the pointer is still over its pane.
  public static let leaseSeconds = 3.0
  /// How often the owner confirms it while the pointer stays over its pane.
  public static let renewSeconds = 1.0
  /// How often the watchdog looks at the record.
  public static let watchdogSeconds = 1.0
  /// How often a watchdog waiting for Rex to be opened again looks whether it runs.
  public static let rexPollSeconds = 3.0
  /// How long it then gives Rex to start before switching.
  public static let rexSettleSeconds = 2.0
  /// How long it keeps trying, from when Rex is back, before leaving the record for the next start or doctor.
  public static let rexReconnectSeconds = 30.0
  /// The longest backoff between those tries.
  public static let rexRetryMaxSeconds = 8.0
  /// How long a switch through AppleScript waits, after each run of Rex's action, for Rex to store the new value (it
  /// writes it a moment after the action returns, usually within 0.3 s), and how often it reads it meanwhile.
  public static let stepWaitSeconds = 1.5
  public static let stepPollSeconds = 0.02
  /// With a detached window in front (no sidebar, and an AppleScript `perform` there opens panes): how long a skipped
  /// pause's answer is kept before Rex is asked again; how soon a pane tries its deferred restore again; how often the
  /// watchdog looks; and how long a restore waits before it goes through the client action instead.
  public static let detachedPauseBackoffSeconds = 2.0
  public static let detachedRetrySeconds = 1.0
  public static let detachedPollSeconds = 3.0
  public static let detachedRestoreFallbackSeconds = 60.0
  /// How long it waits for Rex at most.
  public static let rexWaitSeconds = 24 * 3600.0
}

/// Whether the guard runs: on unless `REXMD_SWIPE_GUARD` is `0`, `off`, `false` or `no`.
public func swipeGuardEnabled(environment: [String: String]) -> Bool {
  guard let value = environment["REXMD_SWIPE_GUARD"]?.lowercased() else { return true }
  return !["0", "off", "false", "no"].contains(value)
}

/// The shared record of a pause: what to turn the swipe back to, who owns the pause, and when the owner last renewed
/// it (seconds since 1970; nil when unknown, which counts as run out).
public struct SwipeGuardRecord: Codable, Equatable, Sendable {
  public var original: String
  public var owner: Int32
  public var renewedAt: Double?
  /// A switch was begun from this record and has not been seen through: written before the first step, so a switch
  /// that stops midway, leaving Rex's setting on `option_swipe` (a step of Rex's action the guard made), is known as
  /// the guard's own and turned back to `swipe`, never taken for the user's choice.
  public var switching: Bool

  public init(original: String, owner: Int32, renewedAt: Double?, switching: Bool = false) {
    self.original = original
    self.owner = owner
    self.renewedAt = renewedAt
    self.switching = switching
  }

  /// Read leniently: a record missing its original value was still written over `swipe`, the only value the guard
  /// turns off; one from before the marker has no switch under way.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    original = try container.decodeIfPresent(String.self, forKey: .original) ?? SidebarSwipe.swipe.rawValue
    owner = try container.decode(Int32.self, forKey: .owner)
    renewedAt = try container.decodeIfPresent(Double.self, forKey: .renewedAt)
    switching = try container.decodeIfPresent(Bool.self, forKey: .switching) ?? false
  }

  /// This record, marked or not as a switch under way.
  public func marked(_ switching: Bool = true) -> SwipeGuardRecord {
    var record = self
    record.switching = switching
    return record
  }
}

/// What happened, for the guard to act on.
public enum SwipeGuardEvent: Equatable, Sendable {
  /// The pointer is over this pane: reported by the terminal, or still there at a renewal.
  case enter
  /// The pointer left this pane, or the viewer is quitting.
  case leave
  /// A viewer starting, `rexmd doctor` or the watchdog: ends a pause whose owner is gone or whose lease ran out.
  case recover
  /// `rexmd uninstall`: ends any pause, whoever owns it.
  case release
}

/// What becomes of the record file.
public enum SwipeGuardFileChange: Equatable, Sendable {
  case keep
  case write(SwipeGuardRecord)
  case delete
}

/// The guard's answer to an event: the switch to make, if any, and the record file's change. The file changes only
/// when the switch succeeded (or there was none).
public struct SwipeGuardStep: Equatable, Sendable {
  public var change: SwipeSwitch?
  public var file: SwipeGuardFileChange

  public init(change: SwipeSwitch?, file: SwipeGuardFileChange) {
    self.change = change
    self.file = file
  }
}

/// The guard's decision for `event`, given Rex's stored setting (`stored`, nil for none), the shared record, this
/// process's id, the time (seconds since 1970) and which processes are alive.
///
/// The guard pauses only a `swipe` setting, so a pause always ends with `swipe` again, whatever the record's
/// `original` says. A record holds while the setting is still `off`, or while it is `option_swipe` under a record
/// marked `switching` (a pause that stopped midway, which the guard made): once the user changed it otherwise, theirs
/// stands and the record is dropped. A marked record over `swipe` (a switch whose step may still land) is kept until
/// its lease runs out or its owner is gone. Nothing is ever switched when the setting was not `swipe` to begin with.
public func swipeGuardStep(
  _ event: SwipeGuardEvent, stored: String?, record: SwipeGuardRecord?, selfPID: Int32, now: Double,
  isAlive: (Int32) -> Bool
) -> SwipeGuardStep {
  let setting = SidebarSwipe(stored: stored)
  let marked = record?.switching == true
  let held = setting == .off || (marked && setting == .optionSwipe) ? record : nil
  let landing = marked && setting == .swipe ? record : nil
  let dropStale = SwipeGuardStep(change: nil, file: record == nil ? .keep : .delete)
  let restore = SwipeGuardStep(change: .restore, file: .delete)
  let nothing = SwipeGuardStep(change: nil, file: .keep)
  // At a viewer's start its own id on the record is an earlier process's that had the same id.
  func ownerGone(_ record: SwipeGuardRecord) -> Bool { record.owner == selfPID || !isAlive(record.owner) }
  switch event {
  case .enter:
    let mine = SwipeGuardRecord(original: SidebarSwipe.swipe.rawValue, owner: selfPID, renewedAt: now)
    // A pause left on option-swipe is finished.
    if held != nil { return SwipeGuardStep(change: setting == .off ? nil : .pause, file: .write(mine)) }
    guard setting == .swipe else { return dropStale }
    return SwipeGuardStep(change: .pause, file: .write(mine))
  case .leave:
    if landing != nil { return nothing }
    guard let held else { return dropStale }
    return held.owner == selfPID ? restore : nothing
  case .recover:
    if let landing { return ownerGone(landing) || !leaseHolds(landing, now: now) ? dropStale : nothing }
    guard let held else { return dropStale }
    return ownerGone(held) || !leaseHolds(held, now: now) ? restore : nothing
  case .release:
    return held == nil ? dropStale : restore
  }
}

/// What the watchdog does after each look at the record (`SwipeWatchdog.run`), at `now`, seconds since 1970.
///
/// While a pause is held it looks again every `interval`. A pause that could not be ended because Rex is not running is
/// waited out: the watchdog looks whether Rex runs every `rexPollSeconds`, for up to `rexWaitSeconds`. Once Rex is back
/// it is given `rexSettleSeconds`, then tried with a growing backoff for up to `rexReconnectSeconds`. A switch that
/// fails while Rex runs and was never missed stops it at once, as does giving up: the record stays for the next viewer
/// to start, or `rexmd doctor`.
public struct SwipeWatchdogPlan: Equatable, Sendable {
  public enum Next: Equatable, Sendable {
    case stop
    /// Look again after that many seconds.
    case check(Double)
    /// Wait until Rex runs, or until the wait is over.
    case waitForRex
  }

  let interval: Double
  /// When the watchdog found Rex gone with a pause to end; nil while it has not missed Rex.
  private(set) var rexGoneSince: Double?
  /// When it saw Rex again after that, and the tries made since.
  private(set) var rexBackSince: Double?
  private(set) var retries = 0

  public init(interval: Double = SwipeGuardTiming.watchdogSeconds) { self.interval = interval }

  /// What to do after `result`, one look at the record, with Rex running or not. A restore deferred for a detached
  /// window is looked at again every `detachedPollSeconds`; the runner itself goes through the client action once it
  /// has waited `detachedRestoreFallbackSeconds`.
  public mutating func next(after result: SwipeGuardResult, rexIsRunning: Bool, now: Double) -> Next {
    guard result.after != nil else { return .stop }
    if result.deferred { return .check(SwipeGuardTiming.detachedPollSeconds) }
    if result.applied {
      self = SwipeWatchdogPlan(interval: interval)
      return .check(interval)
    }
    guard rexIsRunning else {
      rexBackSince = nil
      retries = 0
      let since = rexGoneSince ?? now
      rexGoneSince = since
      return now - since >= SwipeGuardTiming.rexWaitSeconds ? .stop : .waitForRex
    }
    guard rexGoneSince != nil else { return .stop }
    let back = rexBackSince ?? now
    rexBackSince = back
    guard now - back < SwipeGuardTiming.rexReconnectSeconds else { return .stop }
    let delay = min(Double(1 << min(retries, 16)), SwipeGuardTiming.rexRetryMaxSeconds)
    retries += 1
    return .check(delay)
  }

  /// Whether the wait for Rex is over at `now`.
  public func hasWaitedLongEnough(now: Double) -> Bool {
    rexGoneSince.map { now - $0 >= SwipeGuardTiming.rexWaitSeconds } ?? true
  }

  /// Rex runs again: its tries count from `now`.
  public mutating func rexCameBack(now: Double) {
    rexBackSince = now
    retries = 0
  }
}

/// Whether `record`'s lease still holds at `now`: renewed at most `leaseSeconds` ago, and not in the future (a clock
/// set back).
func leaseHolds(_ record: SwipeGuardRecord, now: Double) -> Bool {
  guard let renewedAt = record.renewedAt else { return false }
  let age = now - renewedAt
  return age >= -SwipeGuardTiming.leaseSeconds && age <= SwipeGuardTiming.leaseSeconds
}

// MARK: Rex

/// How a switch reaches Rex.
public enum SwipeSwitchRoute: Equatable, Sendable {
  /// AppleScript asks Rex.app to perform its own setting action, which takes no value there, so each run steps the
  /// setting on (`sidebarSwipeSteps`): handled inside Rex, with no notice and nothing in init.lua. Needs macOS to let
  /// it automate Rex (Privacy & Security, Automation).
  case appleScript
  /// `rex api call client.perform` with the same action and the value: Rex shows a notice for every action another
  /// client asks for, so it is only the fallback when AppleScript fails.
  case clientPerform
}

/// What a switch came to.
public enum SwipeSwitchOutcome: Equatable, Sendable {
  /// Rex's setting is the switch's.
  case made
  case failed
  /// Not made, as a detached window is in front; `moved` when a step of it was performed before that.
  case deferred(moved: Bool)
}

/// What one run of `RexSidebarSwipe.appleScriptArguments` answered.
public enum SwipeScriptResult: Equatable, Sendable {
  case performed
  /// A detached window is in front: nothing was performed.
  case detached
  /// It did not run, failed (Automation denied, say) or answered something else: taken as not performed.
  case failed
}

/// The script's answer from its exit status (nil when it did not run or ran past its time) and output.
public func swipeScriptResult(status: Int32?, output: String) -> SwipeScriptResult {
  guard status == 0 else { return .failed }
  switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
  case "ok": return .performed
  case "detached": return .detached
  default: return .failed
  }
}

/// Whether a restore deferred for a detached window since `deferredSince` has waited long enough, at `now`, to go
/// through the client action instead, which shows a notice but opens nothing: the user is not left without their
/// swipe while they work in a detached window.
public func detachedRestoreFallsBack(deferredSince: Double, now: Double) -> Bool {
  now - deferredSince >= SwipeGuardTiming.detachedRestoreFallbackSeconds
}

/// Whether `rex actions --json` (the actions init.lua defines) lists both of the key block's sidebar swipe actions;
/// nil when the list cannot be read. The key block refresh checks with it that Rex read the new block.
public func rexListsSwipeActions(serverActions: Data) -> Bool? {
  guard let object = try? JSONSerialization.jsonObject(with: serverActions) as? [String: Any],
    let actions = object["actions"] as? [[String: Any]]
  else { return nil }
  let names = Set(actions.compactMap { $0["name"] as? String })
  return names.contains(RexSidebarSwipe.pauseAction) && names.contains(RexSidebarSwipe.restoreAction)
}

/// The Rex side of the guard: where the setting is, and the two ways to switch it.
public enum RexSidebarSwipe {
  /// Rex.app's bundle id, which is also its preferences domain, and the key of the setting.
  public static let bundleID = "com.superlogical.rex"
  public static let defaultsDomain = bundleID
  public static let defaultsKey = "Workspace.sidebarSwipe"
  /// Rex's action that changes the setting live. Writing the preference from outside Rex does not.
  public static let action = "client.setting.interface.window.sidebar_swipe"
  /// The init.lua actions (in `RexKeyBlock`) that queue that action from inside Rex, to `off` and back to `swipe`.
  /// The guard no longer runs them: performed through AppleScript while a detached window (a tab moved out to a window
  /// of its own) is the one used last, an init.lua action makes Rex open a new window. They stay in Rex's command
  /// palette, the second as the way to turn the swipe back on by hand.
  public static let pauseAction = "rexmd_sidebar_swipe_off"
  public static let restoreAction = "rexmd_sidebar_swipe_on"
  /// The origin `client.perform` reports. It does not keep Rex from showing its notice.
  public static let origin = "key"
  public static let osascript = "/usr/bin/osascript"
  /// The most runs of Rex's action one switch makes: once round its three values.
  public static let maxSteps = 3

  /// `osascript` arguments asking Rex, named by bundle id, to perform its own setting action once, unless a detached
  /// window (a tab moved out to a window of its own) is in front: there any `perform` opens windows or panes, so the
  /// script answers `detached` and performs nothing. Rex's `current session` is missing then, and reading it opens
  /// nothing. The check and the action are in one script, so no other window comes in front between them.
  public static let appleScriptArguments = [
    "tell application id \"\(bundleID)\"",
    "if (get current session) is missing value then return \"detached\"",
    "perform \"\(action)\"",
    "return \"ok\"",
    "end tell",
  ].flatMap { ["-e", $0] }

  /// `rex api call client.perform` asking `clientID` to make `change`.
  public static func performArguments(clientID: String, change: SwipeSwitch) -> [String] {
    let request: [String: Any] = [
      "client_id": clientID, "action": action, "args": ["value": change.value.rawValue], "origin": origin,
    ]
    let data = (try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])) ?? Data()
    return ["api", "call", "client.perform", String(decoding: data, as: UTF8.self)]
  }
}

/// The Rex clients whose setting the guard switches, from `rex client list --json`: the one `requested` names
/// (`REX_CLIENT`, a label or an id); else the app clients showing `session`, this pane's session; else every app
/// client (the setting is Rex.app's, and normally there is one). Empty when none matches or the list cannot be read.
public func swipeGuardClients(clientList: Data, session: String?, requested: String?) -> [String] {
  guard let object = try? JSONSerialization.jsonObject(with: clientList) as? [String: Any],
    let clients = object["clients"] as? [[String: Any]]
  else { return [] }
  let entries: [(id: String, label: String?, isApp: Bool, sessions: [String])] = clients.compactMap { client in
    guard let id = client["client_id"] as? String else { return nil }
    let info = client["info"] as? [String: Any]
    return (id, info?["label"] as? String, info?["kind"] as? String == "app", client["session_ids"] as? [String] ?? [])
  }
  if let requested, !requested.isEmpty {
    return entries.first { $0.id == requested || $0.label == requested }.map { [$0.id] } ?? []
  }
  let apps = entries.filter(\.isApp)
  if let session {
    let showing = apps.filter { $0.sessions.contains(session) }
    if !showing.isEmpty { return showing.map(\.id) }
  }
  return apps.map(\.id)
}

/// Rex's stored sidebar swipe setting, read fresh from its preferences; nil when the key is missing (the default,
/// `swipe`).
public func rexSidebarSwipeSetting() -> String? {
  let domain = RexSidebarSwipe.defaultsDomain as CFString
  CFPreferencesAppSynchronize(domain)
  return CFPreferencesCopyAppValue(RexSidebarSwipe.defaultsKey as CFString, domain) as? String
}

/// Whether process `pid` is alive (one of another user counts too).
public func isProcessAlive(_ pid: Int32) -> Bool {
  guard pid > 0 else { return false }
  return kill(pid, 0) == 0 || errno == EPERM
}
