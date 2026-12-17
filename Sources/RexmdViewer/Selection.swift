import Foundation
import RexmdLayout
import RexmdTerminal

/// Counts presses in a run: a press within `interval` seconds and `slopPx` pixels of the previous one adds to its
/// count, up to 3 (a triple click); a fourth starts again at 1.
public struct ClickCounter: Sendable {
  public static let interval = 0.4
  public static let slopPx = 8

  private var last: (x: Int, y: Int, t: Double, count: Int)?

  public init() {}

  /// A press at (`x`, `y`) at time `t`. Returns 1 for a single click, 2 for a double, 3 for a triple.
  public mutating func press(x: Int, y: Int, at t: Double) -> Int {
    var count = 1
    if let last, t - last.t <= Self.interval, abs(x - last.x) <= Self.slopPx, abs(y - last.y) <= Self.slopPx,
      last.count < 3
    {
      count = last.count + 1
    }
    last = (x, y, t, count)
    return count
  }
}

/// A selection grown by dragging: the range the press covered and the range under the pointer, both in whole units
/// (characters, words or paragraphs). The selection runs from the start of the earlier to the end of the later, so the
/// word or paragraph pressed stays selected whichever way the pointer goes.
public struct SelectionDrag: Equatable, Sendable {
  public var anchor: NSRange
  public var head: NSRange

  public init(anchor: NSRange, head: NSRange) {
    self.anchor = anchor
    self.head = head
  }

  /// The selected characters; `nil` when they are none, as after a plain click.
  public var range: NSRange? {
    let start = min(anchor.location, head.location), end = max(anchor.upperBound, head.upperBound)
    return end > start ? NSRange(location: start, length: end - start) : nil
  }

  /// The selection's fixed end and moving end as boundaries, for the keyboard to carry on from: the far side of the
  /// pressed unit stays, the pointer's side moves.
  public var ends: (anchor: Int, focus: Int) {
    if head.location < anchor.location { return (anchor.upperBound, head.location) }
    return (anchor.location, max(anchor.upperBound, head.upperBound))
  }
}

/// The characters between boundaries `anchor` and `focus`, in either order; nil when they are equal.
public func selectionRange(anchor: Int, focus: Int) -> NSRange? {
  let start = min(anchor, focus), end = max(anchor, focus)
  return end > start ? NSRange(location: start, length: end - start) : nil
}

/// What a key does to the selection.
public enum SelectionKeyCommand: Equatable, Sendable {
  /// Move the focus end, keeping the anchor.
  case extend(SelectionStep)
  case selectAll, copy, clear
}

/// The selection command for `key`, the standard macOS set: Shift with the arrows extends by character or line, with
/// Option by word or paragraph, with Cmd to the line's or the document's ends; Cmd-A selects all, Cmd-C copies, Escape
/// clears. Nil for every other key, including the unmodified arrows, which scroll.
public func selectionKeyCommand(_ key: Key) -> SelectionKeyCommand? {
  switch key {
  case .command("a"): return .selectAll
  case .command("c"): return .copy
  case .escape: return .clear
  case .modifiedArrow(let arrow, shift: true, let option, let command):
    let step: SelectionStep
    switch (arrow, command, option) {
    case (.left, true, _): step = .lineStart
    case (.right, true, _): step = .lineEnd
    case (.up, true, _): step = .documentStart
    case (.down, true, _): step = .documentEnd
    case (.left, false, true): step = .wordBackward
    case (.right, false, true): step = .wordForward
    case (.up, false, true): step = .paragraphStart
    case (.down, false, true): step = .paragraphEnd
    case (.left, false, false): step = .characterBackward
    case (.right, false, false): step = .characterForward
    case (.up, false, false): step = .lineUp
    case (.down, false, false): step = .lineDown
    }
    return .extend(step)
  default: return nil
  }
}

/// The scroll offset that brings a line from page position `top` to `bottom` into a view `viewHeight` tall at
/// `offset`, with `margin` to spare where it can; nil when the line is in view already.
public func offsetRevealing(top: Double, bottom: Double, offset: Double, viewHeight: Double, margin: Double) -> Double? {
  if top < offset { return max(0, top - margin) }
  if bottom > offset + viewHeight { return bottom + margin - viewHeight }
  return nil
}

/// How far the view moves in one frame while a selection drag holds the pointer at `pointerY` (pane pixels) within
/// `margin` of the top or bottom edge of the page area `viewTop ..< viewBottom`, or beyond it: negative near the top,
/// positive near the bottom, 0 elsewhere. The terminal may stop reporting the pointer once it leaves the pane, so the
/// margin inside the edge is enough to start scrolling. Faster the deeper the pointer is, from 2 px a frame at the
/// margin's inner side up to `maxStepPx`.
public func autoscrollStep(
  pointerY: Int, viewTop: Int, viewBottom: Int, margin: Int, maxStepPx: Double = 160
) -> Double {
  let margin = max(0, min(margin, (viewBottom - viewTop) / 3))
  let depth: Int
  if pointerY < viewTop + margin {
    depth = -(viewTop + margin - pointerY)
  } else if pointerY >= viewBottom - margin {
    depth = pointerY - (viewBottom - margin) + 1
  } else {
    return 0
  }
  let magnitude = min(maxStepPx, 2 + Double(abs(depth)) / 3)
  return depth < 0 ? -magnitude : magnitude
}

/// What the bar says about copying: `Copying…` while a copy waits for the rest of the document to be built, `Copied`
/// for `shownSeconds` after the last copy that put text on the pasteboard, else nothing.
public func copyStatus(isCopying: Bool, copiedAt: Double?, now: Double, shownSeconds: Double = 1.5) -> String? {
  if isCopying { return "Copying…" }
  if let copiedAt, now >= copiedAt, now - copiedAt < shownSeconds { return "Copied" }
  return nil
}
