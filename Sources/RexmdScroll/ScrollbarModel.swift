/// The overlay scrollbar: where its thumb goes, when it shows, and how it fades. Sizes are device pixels in the pane,
/// y growing downward from its top.
///
/// The thumb is 8 pt wide, 3 pt from the right edge, at least 32 pt long and never longer than its track, which runs
/// from below the bar to the bottom of the page area. It shows on a scroll, or when the pointer comes within 16 pt of
/// the right edge below the bar; it stays solid (step 3) for 1.2 s after the latest of those, then steps down to 2, 1
/// and 0 (hidden) at 80 ms intervals.
///
/// Times are in seconds from any clock that only moves forward; an earlier time than the latest one passed in does not
/// shorten the scrollbar's showing, and a time that is not finite is ignored. The model reads no clock.
public struct ScrollbarModel: Sendable {
  public var trackHeightPx = 0, trackTopPx = 0, paneWidthPx = 0
  /// How wide the thumb is drawn.
  public let thumbWidthPx: Int
  /// Where the thumb's left edge is drawn.
  public var thumbLeftPx: Int { paneWidthPx - rightInsetPx - thumbWidthPx }

  private let rightInsetPx, minimumLengthPx, revealWidthPx: Int
  /// Shown from the latest scroll or nearby pointer.
  private var fade = FadeTimer()

  public init(scale: Double) {
    func px(_ points: Double) -> Int { Int((points * scale).rounded()) }
    thumbWidthPx = px(8)
    rightInsetPx = px(3)
    minimumLengthPx = px(32)
    revealWidthPx = px(16)
  }

  /// The thumb's length: the track's share that the view is of the page, at least 32 pt and at most the track.
  /// 0, meaning no thumb, when the page is no taller than the view, the track has no height, or a size is not finite.
  public func thumbLengthPx(viewHeight: Double, pageHeight: Double) -> Int {
    guard viewHeight.isFinite, pageHeight.isFinite, viewHeight > 0, pageHeight > viewHeight, trackHeightPx > 0
    else { return 0 }
    let proportional = Int((Double(trackHeightPx) * viewHeight / pageHeight).rounded())
    return min(trackHeightPx, max(minimumLengthPx, proportional))
  }

  /// The thumb's top for the page at `offset` of `maxOffset`: the top of the track at offset 0, the bottom of the
  /// thumb at the bottom of the track at `maxOffset`. An offset outside `0...maxOffset` is held to it; with nothing to
  /// scroll, or a thumb that fills the track, the top of the track.
  public func thumbTopPx(offset: Double, maxOffset: Double, thumbLength: Int) -> Int {
    let travel = max(0, trackHeightPx - thumbLength)
    guard maxOffset.isFinite, maxOffset > 0, offset.isFinite else { return trackTopPx }
    let fraction = min(max(offset / maxOffset, 0), 1)
    return trackTopPx + Int((Double(travel) * fraction).rounded())
  }

  /// The page offset that puts the thumb's top at `top`: the inverse of `thumbTopPx`, held to `0...maxOffset`. 0 when
  /// there is nothing to scroll or the thumb fills the track.
  public func offset(forThumbTop top: Int, maxOffset: Double, thumbLength: Int) -> Double {
    let travel = trackHeightPx - thumbLength
    guard maxOffset.isFinite, maxOffset > 0, travel > 0 else { return 0 }
    let fraction = min(max(Double(top - trackTopPx) / Double(travel), 0), 1)
    return maxOffset * fraction
  }

  /// Shows the scrollbar from `t`.
  public mutating func noteScroll(at t: Double) {
    fade.show(at: t)
  }

  /// Shows the scrollbar from `t` when the pointer is within 16 pt of the right edge and below the bar, so reaching
  /// for the toggle at the bar's right end does not.
  public mutating func pointerMoved(x: Int, y: Int, at t: Double) {
    guard isInRevealZone(x: x), y >= trackTopPx else { return }
    noteScroll(at: t)
  }

  /// How visible the scrollbar is at `t`: 3 solid, 2 and 1 fading, 0 hidden.
  public func opacityStep(at t: Double) -> Int {
    fade.opacityStep(at: t)
  }

  /// Whether the pointer at `x`, `y` can grab the thumb: along its length, anywhere within 16 pt of the right edge,
  /// which is wider than the thumb so it is easy to catch. Never for a thumb of no length.
  public func isOverThumb(x: Int, y: Int, thumbTop: Int, thumbLength: Int) -> Bool {
    thumbLength > 0 && isInRevealZone(x: x) && (thumbTop..<thumbTop + thumbLength).contains(y)
  }

  private func isInRevealZone(x: Int) -> Bool {
    x >= paneWidthPx - revealWidthPx && x < paneWidthPx
  }
}

/// How an overlay scroll indicator fades: solid (step 3) for 1.2 s after the latest `show(at:)`, then steps 2, 1 and 0
/// (hidden) at 80 ms intervals. Used by the page's scrollbar and by a code block's sideways indicator.
///
/// Times are in seconds from any clock that only moves forward; an earlier time than the latest one passed in does not
/// shorten the showing, and a time that is not finite is ignored. The timer reads no clock.
public struct FadeTimer: Sendable {
  /// The time of the latest showing, nil before any.
  private var shownAt: Double?

  public init() {}

  public mutating func show(at t: Double) {
    guard t.isFinite else { return }
    shownAt = max(shownAt ?? t, t)
  }

  /// How visible the indicator is at `t`: 3 solid, 2 and 1 fading, 0 hidden.
  public func opacityStep(at t: Double) -> Int {
    guard let shownAt, t.isFinite else { return 0 }
    let fading = t - shownAt - Self.solidSeconds
    guard fading >= 0 else { return 3 }
    guard fading < 2 * Self.stepSeconds else { return 0 }
    return 2 - Int(fading / Self.stepSeconds)
  }

  private static let solidSeconds = 1.2
  private static let stepSeconds = 0.08
}
