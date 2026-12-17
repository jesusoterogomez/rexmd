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
  /// Precise trackpad events received from the system-wide monitor.
  public var nativeEvents: Int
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
  /// The longest time between the starts of two frames since the first paint: how long the main thread stalled.
  public var longestFrameGapMs: Double
  /// Milliseconds from the latest `G`/End to the view resting at the true end; nil before one completes.
  public var lastEndFollowMs: Double?
  /// Whether the file is gone and `File not found` shows.
  public var fileMissing: Bool
  /// The shown theme's background, as `#rrggbb`.
  public var background: String
  /// Whether pages for a new theme or a changed file are being laid out to replace the shown ones.
  public var replacing: Bool
  /// Milliseconds from the latest theme or file change to its pages replacing the shown ones; nil before one.
  public var lastSwapMs: Double?
  /// Frame-path work (Goal 4) over the frames that moved the view and ran no layout step: from the frame's start to
  /// the end of its write, in milliseconds.
  public var frameWork: FrameWorkSummary
  /// Visible tiles that frames scrolling the view left for a later frame, to stay within the frame-work budget.
  public var deferredTiles: Int
  /// The pane size last read, `<columns>x<rows> <width>x<height>px`; empty before one.
  public var pane: String
  /// Until the first paint, what it waits for; nil once painted.
  public var waitingFor: String?
  /// The shown page's selection as its first character and length; nil for none.
  public var selection: [Int]? = nil
  /// The text of the last copy (`y`, `Y`, Cmd-C); nil before one.
  public var copiedText: String? = nil
  /// The longest frame while a selection drag was in progress, in milliseconds.
  public var longestDragFrameMs: Double = 0
  /// Frames while a selection drag was in progress, how many of them took over 4 ms, and in how many the system
  /// pointer was the I-beam.
  public var dragFrames: [Int] = [0, 0, 0]
  /// What the bar says about copying (`Copying…`, `Copied`); nil for nothing.
  public var barStatus: String? = nil
  /// Tiles made by redrawing only their changed rows, and tiles drawn whole.
  public var tilesPartialWhole: [Int] = [0, 0]
  /// Bytes of tile pixels kept for redrawing only changed rows.
  public var keptTileBytes: Int = 0
  /// Milliseconds from the last Cmd-C to its text on the pasteboard.
  public var lastCopyMs: Double? = nil
  /// Whether the viewer has asked for the text I-beam pointer.
  public var pointerIsText: Bool = false
  /// The page content's zoom; 1 is the normal size.
  public var zoom: Double = 1
  /// Frames that applied a new width: `[count, over 16 ms, longest ms, its apply ms, its draw ms]`.
  public var resizeFrames: [Double] = []
  /// The shown page's code blocks scrolled sideways: device pixels by block number in page order (from 0).
  public var codeOffsetsPx: [String: Double] = [:]
  /// Find: the query while a search is on the page (the field open or kept), and the count as the bar shows it.
  public var findQuery: String? = nil
  public var findStatus: String? = nil
  /// Whether the find field is open, and the current match's characters (`[location, length]`).
  public var findOpen: Bool = false
  public var findCurrent: [Int]? = nil

  public init(
    mode: String, offset: Double, pageHeightPx: Int, widthPx: Int, tiles: Int, nativeEvents: Int, tooSmall: Bool,
    firstPaintMs: Double?, layoutComplete: Bool = false, followingEnd: Bool = false, longestFrameGapMs: Double = 0,
    lastEndFollowMs: Double? = nil, fileMissing: Bool = false, background: String = "", replacing: Bool = false,
    lastSwapMs: Double? = nil, firstPaintAfterSizeMs: Double? = nil, frameWork: FrameWorkSummary = FrameWorkSummary(),
    deferredTiles: Int = 0, pane: String = "", waitingFor: String? = nil
  ) {
    self.frameWork = frameWork
    self.deferredTiles = deferredTiles
    self.pane = pane
    self.waitingFor = waitingFor
    self.firstPaintAfterSizeMs = firstPaintAfterSizeMs
    self.fileMissing = fileMissing
    self.background = background
    self.replacing = replacing
    self.lastSwapMs = lastSwapMs
    self.layoutComplete = layoutComplete
    self.followingEnd = followingEnd
    self.longestFrameGapMs = longestFrameGapMs
    self.lastEndFollowMs = lastEndFollowMs
    self.mode = mode
    self.offset = offset
    self.pageHeightPx = pageHeightPx
    self.widthPx = widthPx
    self.tiles = tiles
    self.nativeEvents = nativeEvents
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

  public mutating func update(_ state: DebugState, at t: Double) {
    guard state != written, t - writtenAt >= minimumInterval else { return }
    write(state)
    written = state
    writtenAt = t
  }
}
