import Foundation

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
}

/// How far the view moves in one frame while a selection drag holds the pointer `pointerY` (pane pixels) outside the
/// page area `viewTop ..< viewBottom`: negative above it, positive below it, 0 inside it. Faster the further out the
/// pointer is, from 4 px a frame up to `maxStepPx`.
public func autoscrollStep(pointerY: Int, viewTop: Int, viewBottom: Int, maxStepPx: Double = 160) -> Double {
  let distance: Int
  if pointerY < viewTop {
    distance = pointerY - viewTop
  } else if pointerY >= viewBottom {
    distance = pointerY - viewBottom + 1
  } else {
    return 0
  }
  let magnitude = min(maxStepPx, max(4, Double(abs(distance)) / 2))
  return distance < 0 ? -magnitude : magnitude
}

/// Lines `lines` (1-based, inclusive) of `source`, joined with `\n`. Lines end at `\n`, `\r\n` or `\r`, as the parser
/// ends them; lines past the end are left out.
public func sourceText(lines: ClosedRange<Int>, of source: String) -> String {
  var result: [Substring] = []
  var number = 1
  var start = source.startIndex
  var index = source.startIndex
  func endLine(at end: String.Index) {
    if lines.contains(number) { result.append(source[start..<end]) }
    number += 1
  }
  // `\r\n` is a single `Character` in Swift, so one comparison covers all three endings.
  while index < source.endIndex, number <= lines.upperBound {
    let character = source[index]
    if character == "\n" || character == "\r" || character == "\r\n" {
      endLine(at: index)
      index = source.index(after: index)
      start = index
    } else {
      index = source.index(after: index)
    }
  }
  if number <= lines.upperBound, start < source.endIndex { endLine(at: source.endIndex) }
  return result.joined(separator: "\n")
}
