import Foundation

// The swipe guard: Rex's "Sidebar Swipe Gesture" (a two-finger sideways swipe shows or hides its sidebar) is acted on
// by Rex before rexmd sees the gesture, so sideways scrolling in a rexmd pane would toggle the sidebar. While the
// pointer is over a rexmd pane the guard turns the gesture off, and turns it back on when the pointer leaves. It acts
// only when the user's setting is plain `swipe`.
//
// Several rexmd panes share one record, `swipe-guard.json` in the support directory: the user's setting before the
// guard turned it off, the pane (process id) that owns the pause, and when that pane last confirmed the pointer was
// still over it (a lease). Only the owner turns the swipe back on, so moving from one pane straight to another keeps it
// off. A lease older than `SwipeGuardTiming.leaseSeconds`, or an owner that is gone, means the pause is over: the
// watchdog (`rexmd swipe-watchdog`), the next viewer to start and `rexmd doctor` turn the swipe back on.

/// Rex's sidebar swipe setting, as `client.setting.interface.window.sidebar_swipe` takes it and as Rex stores it in
/// its preferences (`Workspace.sidebarSwipe`).
public enum SidebarSwipe: String, Sendable, Equatable {
  case swipe
  case optionSwipe = "option_swipe"
  case off

  /// The setting Rex has stored: a missing key is Rex's default, `swipe`; a value rexmd does not know is nil.
  public init?(stored: String?) {
    guard let stored else {
      self = .swipe
      return
    }
    self.init(rawValue: stored)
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

  public init(original: String, owner: Int32, renewedAt: Double?) {
    self.original = original
    self.owner = owner
    self.renewedAt = renewedAt
  }

  /// Read leniently: a record missing its original value was still written over `swipe`, the only value the guard
  /// turns off.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    original = try container.decodeIfPresent(String.self, forKey: .original) ?? SidebarSwipe.swipe.rawValue
    owner = try container.decode(Int32.self, forKey: .owner)
    renewedAt = try container.decodeIfPresent(Double.self, forKey: .renewedAt)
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

/// The guard's answer to an event: the setting to switch Rex to, if any, and the record file's change. The file
/// changes only when the switch succeeded (or there was none).
public struct SwipeGuardStep: Equatable, Sendable {
  public var set: SidebarSwipe?
  public var file: SwipeGuardFileChange

  public init(set: SidebarSwipe?, file: SwipeGuardFileChange) {
    self.set = set
    self.file = file
  }
}

/// The guard's decision for `event`, given Rex's stored setting (`stored`, nil for none), the shared record, this
/// process's id, the time (seconds since 1970) and which processes are alive.
///
/// A record holds only while the setting is still `off`: once the user changed it, theirs stands and the record is
/// dropped. Nothing is ever switched when the setting was not `swipe` to begin with.
public func swipeGuardStep(
  _ event: SwipeGuardEvent, stored: String?, record: SwipeGuardRecord?, selfPID: Int32, now: Double,
  isAlive: (Int32) -> Bool
) -> SwipeGuardStep {
  let setting = SidebarSwipe(stored: stored)
  let held = setting == .off ? record : nil
  let dropStale = SwipeGuardStep(set: nil, file: record == nil ? .keep : .delete)
  let restore = { (record: SwipeGuardRecord) in
    SwipeGuardStep(set: SidebarSwipe(rawValue: record.original) ?? .swipe, file: .delete)
  }
  switch event {
  case .enter:
    if let held {
      return SwipeGuardStep(
        set: nil, file: .write(SwipeGuardRecord(original: held.original, owner: selfPID, renewedAt: now)))
    }
    guard setting == .swipe else { return dropStale }
    return SwipeGuardStep(
      set: .off, file: .write(SwipeGuardRecord(original: SidebarSwipe.swipe.rawValue, owner: selfPID, renewedAt: now)))
  case .leave:
    guard let held else { return dropStale }
    return held.owner == selfPID ? restore(held) : SwipeGuardStep(set: nil, file: .keep)
  case .recover:
    guard let held else { return dropStale }
    // At a viewer's start its own id on the record is an earlier process's that had the same id.
    let ownerGone = held.owner == selfPID || !isAlive(held.owner)
    return ownerGone || !leaseHolds(held, now: now) ? restore(held) : SwipeGuardStep(set: nil, file: .keep)
  case .release:
    guard let held else { return dropStale }
    return restore(held)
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

/// The `rex` side of the guard: which client to ask, and how.
public enum RexSidebarSwipe {
  /// Rex.app's preferences domain and the key of the setting.
  public static let defaultsDomain = "com.superlogical.rex"
  public static let defaultsKey = "Workspace.sidebarSwipe"
  /// The client action that changes the setting live. Writing the preference from outside Rex does not.
  public static let action = "client.setting.interface.window.sidebar_swipe"
  /// The origin the change is reported with. Rex shows a notice for a changed setting; no origin found so far
  /// reliably avoids it.
  public static let origin = "key"

  /// `rex api call client.perform` asking `clientID` to switch the setting to `value`.
  public static func performArguments(clientID: String, value: SidebarSwipe) -> [String] {
    let request: [String: Any] = [
      "client_id": clientID, "action": action, "args": ["value": value.rawValue], "origin": origin,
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
