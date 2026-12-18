import Foundation

/// What `--debug-state` writes: the viewer's state, for scripts that drive it without looking at the screen.
public struct DebugState: Codable, Equatable {
  /// `preview` or `raw`.
  public var mode: String
  /// The scroll offset in device pixels, negative or past the end while stretched at an edge.
  public var offset: Double
  public var pageHeightPx: Int
  public var widthPx: Int
  /// Tile images held by the terminal.
  public var tiles: Int
  public var tooSmall: Bool
  /// Milliseconds from the process starting to the first painted frame; nil before it.
  public var firstPaintMs: Double?
  /// Milliseconds from the pane's real size first being seen to the first painted frame; nil before it. A new Rex pane
  /// reports a default size before its real one, so in a new pane this excludes that wait, which `firstPaintMs` counts.
  public var firstPaintAfterSizeMs: Double?
  /// Whether the shown page is laid out whole.
  public var layoutComplete: Bool
  /// Whether `G`/End is still heading for the end.
  public var followingEnd: Bool
  /// The longest time between the starts of two frames since the first paint, after a frame that left the loop at full
  /// rate: how long the main thread stalled. A resting loop's slow frames are not stalls.
  public var longestFrameGapMs: Double
  /// Milliseconds from the latest `G`/End to the view resting at the true end; nil before one completes.
  public var lastEndFollowMs: Double?
  /// Whether pages for a new theme or a changed file are being laid out to replace the shown ones.
  public var replacing: Bool
  /// Frame-path work over the frames that moved the view and ran no layout step: from the frame's start to the end of
  /// its write, in milliseconds. The end-to-end checks hold its median under 2 ms.
  public var frameWork: FrameWorkSummary
  /// The pane size last read, `<columns>x<rows> <width>x<height>px`; empty before one.
  public var pane: String
  /// Until the first paint, what it waits for; nil once painted.
  public var waitingFor: String?
  /// Mermaid renderers made so far, each a web view with the library loaded: 0 while no shown page has had a diagram.
  public var diagramRenderers: Int
  /// Milliseconds from the process starting to the first painted frame whose page shows Mermaid diagrams with none
  /// still waiting to be drawn; nil before it, and for a page without one.
  public var diagramsShownMs: Double?
  /// The first renderer's start, in milliseconds from the process starting: `read` (library read and WebKit loaded),
  /// `webView` (web view made), `script` (library evaluated), `render` (first diagram drawn and decoded). Empty until
  /// a renderer is made.
  public var diagramColdStart: [String: Double]
  /// The frame loop's rate when the state was written, as the frame before chose it: `frames`, `watch` or `rest`
  /// (`LoopRate`). A switch to a slower rate shows with the next write, up to a second later.
  public var loopRate: String

  public init(
    mode: String, offset: Double, pageHeightPx: Int, widthPx: Int, tiles: Int, tooSmall: Bool,
    firstPaintMs: Double?, layoutComplete: Bool = false, followingEnd: Bool = false, longestFrameGapMs: Double = 0,
    lastEndFollowMs: Double? = nil, replacing: Bool = false, firstPaintAfterSizeMs: Double? = nil,
    frameWork: FrameWorkSummary = FrameWorkSummary(), pane: String = "", waitingFor: String? = nil,
    diagramRenderers: Int = 0, diagramsShownMs: Double? = nil, diagramColdStart: [String: Double] = [:],
    loopRate: String = ""
  ) {
    self.diagramRenderers = diagramRenderers
    self.diagramsShownMs = diagramsShownMs
    self.diagramColdStart = diagramColdStart
    self.loopRate = loopRate
    self.frameWork = frameWork
    self.pane = pane
    self.waitingFor = waitingFor
    self.firstPaintAfterSizeMs = firstPaintAfterSizeMs
    self.replacing = replacing
    self.layoutComplete = layoutComplete
    self.followingEnd = followingEnd
    self.longestFrameGapMs = longestFrameGapMs
    self.lastEndFollowMs = lastEndFollowMs
    self.mode = mode
    self.offset = offset
    self.pageHeightPx = pageHeightPx
    self.widthPx = widthPx
    self.tiles = tiles
    self.tooSmall = tooSmall
    self.firstPaintMs = firstPaintMs
  }
}

/// The frame-work figures `--debug-state` reports, in milliseconds.
public struct FrameWorkSummary: Codable, Equatable, Sendable {
  public var frames = 0
  public var medianMs = 0.0
  public var p99Ms = 0.0
  public var maxMs = 0.0

  public init(frames: Int = 0, medianMs: Double = 0, p99Ms: Double = 0, maxMs: Double = 0) {
    self.frames = frames
    self.medianMs = medianMs
    self.p99Ms = p99Ms
    self.maxMs = maxMs
  }
}

/// Collects frame-work durations in 0.01 ms buckets up to 20 ms (longer ones in the last bucket), so recording one and
/// summarising them both take constant time on the frame path. The median and p99 are the upper edge of the bucket
/// holding them; the maximum is exact.
public struct FrameWorkStats: Sendable {
  static let bucketMs = 0.01
  static let bucketCount = 2_000
  private var buckets = [Int](repeating: 0, count: FrameWorkStats.bucketCount)
  private var count = 0
  private var maxMs = 0.0

  public init() {}

  public mutating func record(seconds: Double) {
    let ms = max(0, seconds * 1000)
    buckets[min(Self.bucketCount - 1, Int(ms / Self.bucketMs))] += 1
    count += 1
    maxMs = max(maxMs, ms)
  }

  public var summary: FrameWorkSummary {
    guard count > 0 else { return FrameWorkSummary() }
    func percentile(_ fraction: Double) -> Double {
      let rank = max(1, Int((fraction * Double(count)).rounded(.up)))
      var seen = 0
      for (index, n) in buckets.enumerated() {
        seen += n
        if seen >= rank { return min(maxMs, Double(index + 1) * Self.bucketMs) }
      }
      return maxMs
    }
    func rounded(_ ms: Double) -> Double { (ms * 100).rounded() / 100 }
    return FrameWorkSummary(
      frames: count, medianMs: rounded(percentile(0.5)), p99Ms: rounded(percentile(0.99)), maxMs: rounded(maxMs))
  }
}

/// Writes the debug state when it changes, at most once every `minimumInterval` seconds. A change within the interval
/// is written by the first `update` after it, so feed it every frame.
public struct DebugStateWriter {
  private let minimumInterval: Double
  private let write: (DebugState) -> Void
  private var written: DebugState?
  private var writtenAt = -Double.infinity

  public init(minimumInterval: Double = 0.1, write: @escaping (DebugState) -> Void) {
    self.minimumInterval = minimumInterval
    self.write = write
  }

  /// Writes JSON to `path`, atomically.
  public init(path: String) {
    let url = URL(fileURLWithPath: path)
    self.init { state in
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      guard let data = try? encoder.encode(state) else { return }
      do {
        try data.write(to: url, options: .atomic)
      } catch {
        ViewerLog.write("debug state \(path): \(error.localizedDescription)")
      }
    }
  }

  /// Whether the latest state given has not been written yet, held back by the interval.
  public private(set) var isBehind = false

  public mutating func update(_ state: DebugState, at t: Double) {
    isBehind = state != written
    guard isBehind, t - writtenAt >= minimumInterval else { return }
    write(state)
    written = state
    writtenAt = t
    isBehind = false
  }
}
