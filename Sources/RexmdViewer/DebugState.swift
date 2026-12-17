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

  public init(
    mode: String, offset: Double, pageHeightPx: Int, widthPx: Int, tiles: Int, nativeEvents: Int, tooSmall: Bool,
    firstPaintMs: Double?, layoutComplete: Bool = false, followingEnd: Bool = false, longestFrameGapMs: Double = 0,
    lastEndFollowMs: Double? = nil, fileMissing: Bool = false, background: String = "", replacing: Bool = false,
    lastSwapMs: Double? = nil, firstPaintAfterSizeMs: Double? = nil
  ) {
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
