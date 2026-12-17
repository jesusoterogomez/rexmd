import RexmdTerminal

/// The page's zoom levels, as a browser steps them; 1 is the normal size.
public let zoomLevels: [Double] = [0.5, 0.67, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

/// What a zoom key asks for.
public enum ZoomCommand: Equatable, Sendable { case zoomIn, zoomOut, reset }

/// The zoom command for `key`: Cmd-= or Cmd-+ zooms in, Cmd-- zooms out, Cmd-0 resets; nil for any other key.
public func zoomCommand(_ key: Key) -> ZoomCommand? {
  switch key {
  case .command("="), .command("+"): .zoomIn
  case .command("-"): .zoomOut
  case .command("0"): .reset
  default: nil
  }
}

/// The zoom after `command` from `zoom`: the next level up or down (from the nearest level, for a zoom between levels),
/// clamped to the first and last; 1 for `.reset`.
public func zoom(after command: ZoomCommand, from zoom: Double) -> Double {
  switch command {
  case .reset: return 1
  case .zoomIn: return zoomLevels.first { $0 > zoom + 0.001 } ?? zoomLevels.last!
  case .zoomOut: return zoomLevels.last { $0 < zoom - 0.001 } ?? zoomLevels.first!
  }
}

/// The zoom as the bar shows it, such as `125 %`.
public func zoomLabel(_ zoom: Double) -> String {
  "\(Int((zoom * 100).rounded())) %"
}

/// What the bar's note says at `now`: `Copying…` while a copy is being made, else `note` (`Copied`, a zoom level) for
/// `shownSeconds` after `notedAt`, else nothing. A later note replaces an earlier one and restarts the time.
public func barNote(
  isCopying: Bool, note: String?, notedAt: Double?, now: Double, shownSeconds: Double = 1.5
) -> String? {
  if isCopying { return "Copying…" }
  if let note, let notedAt, now >= notedAt, now - notedAt < shownSeconds { return note }
  return nil
}
