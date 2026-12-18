import CoreGraphics
import RexmdRender
import RexmdTerminal

/// What the pages were built for. They are built again only when this changes: a new height or column count alone
/// reuses them.
public struct PageBuild: Equatable, Sendable {
  public var widthPx: Int
  public var scale: Double

  public init(widthPx: Int, scale: Double) {
    self.widthPx = widthPx
    self.scale = scale
  }
}

/// What a new pane size writes, and whether every placement is gone afterwards so the next frame must place everything.
public struct SizeChange: Equatable, Sendable {
  public var commands: String
  public var placementsGone: Bool

  public init(commands: String, placementsGone: Bool) {
    self.commands = commands
    self.placementsGone = placementsGone
  }
}

/// Entering a too-small pane deletes every placement and writes the message; leaving it clears the message. A size
/// change between two drawable sizes writes nothing here.
public func sizeChange(wasTooSmall: Bool, to geometry: ViewerGeometry) -> SizeChange {
  if geometry.isTooSmall { return SizeChange(commands: tooSmallScreen(columns: geometry.pane.columns), placementsGone: true) }
  if wasTooSmall { return SizeChange(commands: "\u{1b}[2J", placementsGone: true) }
  return SizeChange(commands: "", placementsGone: false)
}

/// What a frame does after planning: write a new frame, only write commands already queued, or use the spare time.
public enum TickWork: Equatable, Sendable { case writeFrame, flushOnly, spareTime }

/// A frame is written only when what it places changed. Spare time (preparing tiles, idle layout) is for frames where
/// nothing changed, nothing is queued and nothing animates.
public func tickWork(frameChanged: Bool, hasPending: Bool, isAnimating: Bool) -> TickWork {
  if frameChanged { return .writeFrame }
  return hasPending || isAnimating ? .flushOnly : .spareTime
}

/// Whether a frame starts making another visible tile it lacks. A frame that scrolls the view on the page and at the
/// size of the frame before (`scrolls`) starts one after its first only while it has drawn for less than `limit`
/// seconds (frame-path work stays under 2 ms per frame); the tiles left wait for the next frames. Any other
/// frame, such as the first paint or one after a new size or a mode switch, makes every tile it shows.
public func startsTile(scrolls: Bool, madeOne: Bool, elapsed: Double, limit: Double) -> Bool {
  !scrolls || !madeOne || elapsed < limit
}

/// Whether input read at `now` runs a frame at once. The next refresh (or the 8 ms timer) runs one soon anyway, so a
/// frame that ran less than `period` ago (`FramePacing.inputPeriod`) leaves the input to it: input still reaches the
/// screen within one period.
public func framesAfterInput(now: Double, lastFrameAt: Double, period: Double = 0.008) -> Bool {
  now - lastFrameAt >= period
}

/// What a graphics reply means.
public enum ReplyRoute: Equatable, Sendable {
  /// `OK`, or nothing to do.
  case none
  /// The terminal lost this tile; the cache has forgotten it, so it is made again.
  case tileGone(TileKey)
  /// The terminal lost this chrome image; it is uploaded again.
  case chromeGone(UInt32)
  /// An image the viewer no longer holds; a repaint is enough.
  case unknownGone
  /// Any other failure, for the log.
  case error(String)
}

/// Routes a reply. `ENOENT` (the terminal dropped the image) forgets a cached tile and is never logged; other errors
/// are.
public func routeReply(
  id: UInt32, ok: Bool, message: String, cache: inout TileCache, chromeImageIDs: Set<UInt32>
) -> ReplyRoute {
  guard !ok else { return .none }
  guard message.hasPrefix("ENOENT") else { return .error("graphics reply for image \(id): \(message)") }
  if let key = cache.forget(imageID: id) { return .tileGone(key) }
  return chromeImageIDs.contains(id) ? .chromeGone(id) : .unknownGone
}

/// Tiles of page `pageIndex` covering `rects` have new pixels. A cached tile that is placed becomes stale (made again
/// under a new id when next placed, so its old pixels stay up until then); any other is forgotten and its image
/// returned for deleting.
public func invalidateTiles(
  covering rects: [CGRect], pageIndex: Int, cache: inout TileCache, placed: Set<UInt32>
) -> (stale: Set<TileKey>, deleted: [UInt32]) {
  var stale: Set<TileKey> = [], deleted: [UInt32] = []
  for rect in rects {
    for index in TileRasterizer.tileIndexes(intersecting: rect) {
      let key = TileKey(page: pageIndex, index: index)
      guard let id = cache.imageID(for: key) else { continue }
      if placed.contains(id) {
        stale.insert(key)
      } else {
        _ = cache.forget(imageID: id)
        deleted.append(id)
      }
    }
  }
  return (stale, deleted)
}

/// Stops remaking a tile the terminal keeps losing.
public typealias TileRetry = LossRetry<TileKey>

/// The chrome images, for pausing the re-upload of one the terminal keeps losing (`LossRetry`).
public enum ChromePart: Hashable, Sendable {
  case bar, progress, thumb, backdrop, footer, findPanel, codeCopy
  /// The diagram viewer's picture, zoom pill and close button.
  case diagramPicture, diagramControls, diagramClose
  /// A wide code block's or diagram's picture while it slides sideways, and its indicator.
  case blockSlide, blockSlideThumb
}

/// Stops remaking an image the terminal keeps losing, or that cannot be made (no shared memory). Three losses of one
/// image, each within 2 s of the one before, pause it for 2 s; the first pause of each image is reported for logging.
public struct LossRetry<Key: Hashable & Sendable>: Sendable {
  public static var failuresBeforePause: Int { 3 }
  public static var pauseSeconds: Double { 2.0 }

  private var failures: [Key: (count: Int, last: Double)] = [:]
  private var pausedUntil: [Key: Double] = [:]
  private var logged: Set<Key> = []

  public init() {}

  /// Records a loss of `key` at `t`. Returns true when it starts the image's first pause, which should be logged.
  public mutating func failed(_ key: Key, at t: Double) -> Bool {
    var record = failures[key] ?? (0, -Double.infinity)
    record.count = t - record.last <= Self.pauseSeconds ? record.count + 1 : 1
    record.last = t
    guard record.count >= Self.failuresBeforePause else {
      failures[key] = record
      return false
    }
    failures[key] = nil
    pausedUntil[key] = t + Self.pauseSeconds
    return logged.insert(key).inserted
  }

  public func mayMake(_ key: Key, at t: Double) -> Bool {
    pausedUntil[key].map { t >= $0 } ?? true
  }

  /// Forgets every image's losses and pauses, as when the pages are rebuilt.
  public mutating func removeAll() {
    failures.removeAll()
    pausedUntil.removeAll()
  }
}

/// Whether a page made for a new theme or a reloaded file can replace the shown one: it is laid out through the
/// reader's place and a view's height below it, so the swap shows the place exactly and draws every visible tile in
/// the same frame, and no spring is moving the view, since the swap moves to the place at once and would end the
/// animation short of its target (a `g` would stop part-way up). `placeEndY` is the new page's position of the top of
/// the line after the reader's anchor line.
public func canSwapIn(
  placeEndY: Double, viewHeightPx: Int, laidOutHeightPx: CGFloat, isLayoutComplete: Bool, isAnimating: Bool
) -> Bool {
  !isAnimating && (isLayoutComplete || placeEndY + Double(viewHeightPx) <= Double(laidOutHeightPx))
}

/// The place the reader wants to be.
///
/// Set whenever the viewer moves the view to a place for the reader (a mode switch, a new width, new pages swapped
/// in), and kept until the reader scrolls or `G` takes the view to the end. Placing later pages starts from it rather
/// than from the view, which may be clamped to the end of a shorter page (a file read half-written) or still at an
/// estimate, so a short version followed by the full text brings the reader back to their line.
public struct ReaderPlace: Equatable, Sendable {
  public private(set) var wanted: SourceAnchor?
  /// Whether the view is at `wanted` only by estimate, waiting for layout to reach it on the shown page.
  public private(set) var isPending = false
  /// While pending, the view's offset when it was put at the estimate. Relative scrolling meanwhile (keys, wheel,
  /// gestures) moves the view from there and is added to the place once it is reached; absolute moves forget the place.
  public private(set) var estimateOffset: Double?

  public init() {}

  /// The place to keep: the one wanted, or else the one `readingView` reads from the view.
  public func current(readingView: () -> SourceAnchor) -> SourceAnchor {
    wanted ?? readingView()
  }

  /// The view was moved to `place` for the reader: exactly, or for now by estimate (`pending`), at `estimateOffset`.
  public mutating func placed(_ place: SourceAnchor, pending: Bool, estimateOffset: Double? = nil) {
    wanted = place
    isPending = pending
    self.estimateOffset = pending ? estimateOffset : nil
  }

  /// Layout reached the pending place and the view is exactly at it.
  public mutating func settled() {
    isPending = false
    estimateOffset = nil
  }

  /// Layout reached the pending place, at `placeY` on the page, with the view at `viewOffset`. Returns where the view
  /// goes: the place, moved by however far the reader scrolled from the estimate meanwhile. A reader who scrolled reads
  /// from the view from then on, so the place is forgotten; otherwise it stays wanted.
  public mutating func settle(placeY: Double, viewOffset: Double) -> Double {
    let scrolled = estimateOffset.map { viewOffset - $0 } ?? 0
    settled()
    if scrolled != 0 { wanted = nil }
    return placeY + scrolled
  }

  /// The reader scrolled, or `G` took over: the view is the place now.
  public mutating func forget() {
    wanted = nil
    isPending = false
    estimateOffset = nil
  }

  /// A relative scroll: it keeps a pending place, to be added to it; otherwise the view becomes the place.
  public mutating func scrolledRelatively() {
    if !isPending { forget() }
  }
}

/// Changes waiting for new pages. A change while none is being replaced starts at once. One while a replacement is
/// being laid out waits until that replacement is shown, the latest waiting change replacing any earlier one, so a file
/// that changes faster than a replacement takes still shows each replacement that completes.
public struct ReplacementQueue<Change> {
  /// The change waiting for the current replacement to be shown.
  public private(set) var held: Change?

  public init() {}

  /// A new change. Returns it when it starts now; otherwise it is held.
  public mutating func submit(_ change: Change, whileReplacing isReplacing: Bool) -> Change? {
    guard isReplacing else { return change }
    held = change
    return nil
  }

  /// The current replacement is shown (or the pages are rebuilt at once): returns the held change, to start next, and
  /// forgets it.
  public mutating func takeHeld() -> Change? {
    defer { held = nil }
    return held
  }
}
