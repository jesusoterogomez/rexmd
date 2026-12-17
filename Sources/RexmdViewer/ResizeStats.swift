/// How long frames take while the pane's width changes, for the debug state: each such frame lays the page out again
/// at the new width and makes its visible tiles, all within that one frame.
struct ResizeStats {
  /// Frames that applied a new width, those over 16 ms (two frame periods), and the longest, in seconds.
  private(set) var frames = 0
  private(set) var slowFrames = 0
  private(set) var longest = 0.0
  /// Of the longest such frame: seconds spent applying the width (new page, place restored) and drawing.
  private(set) var longestApply = 0.0, longestDraw = 0.0

  mutating func record(total: Double, apply: Double, draw: Double) {
    frames += 1
    if total > 0.016 { slowFrames += 1 }
    if total > longest {
      longest = total
      longestApply = apply
      longestDraw = draw
    }
  }

  /// `[frames, frames over 16 ms, longest ms, its apply ms, its draw ms]`.
  var summary: [Double] {
    [Double(frames), Double(slowFrames), Self.ms(longest), Self.ms(longestApply), Self.ms(longestDraw)]
  }

  private static func ms(_ seconds: Double) -> Double { (seconds * 10_000).rounded() / 10 }
}
