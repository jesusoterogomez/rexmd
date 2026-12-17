import CoreGraphics

/// What the viewer shows: the rendered page, or the Markdown source.
public enum ViewMode: Sendable { case preview, raw }

/// `path` as the bar shows it: the home folder written `~`, and, when longer than `maxCharacters`, cut from the left
/// to its last `maxCharacters - 1` characters after a leading `…`. Empty when `maxCharacters` is not positive.
///
/// `home` is replaced only when `path` is the home folder or inside it, so `/Users/jx/a.md` keeps its path with a home
/// of `/Users/j`; a trailing slash on `home` is ignored, and an empty `home` or `/` replaces nothing. Characters are
/// counted as a reader sees them (grapheme clusters), so a flag or an accented letter is never split.
public func displayPath(_ path: String, home: String, maxCharacters: Int) -> String {
  guard maxCharacters > 0 else { return "" }
  var home = Substring(home)
  while home.hasSuffix("/") { home = home.dropLast() }
  var shown = path
  if !home.isEmpty {
    if path == home {
      shown = "~"
    } else if path.hasPrefix(home + "/") {
      shown = "~" + path.dropFirst(home.count)
    }
  }
  guard shown.count > maxCharacters else { return shown }
  return "…" + shown.suffix(maxCharacters - 1)
}

/// Where the top bar's parts go, in pane pixels with y growing downward from the pane's top-left corner.
///
/// The bar is one cell tall. The path starts 12 pt from the left and may run to 12 pt before the `[raw | preview]`
/// toggle, whose two 64 pt segments end 10 pt from the right. The progress strip takes the bottom 2 pt of the bar; the
/// segments are centred in the rows above it, 1 pt from their top and bottom. In a pane too narrow for the toggle and
/// its margins, the path gets no width and the segments shrink, equally, to fit between a 10 pt left margin and the
/// 10 pt right one; no width is ever negative.
public struct ChromeLayout: Equatable, Sendable {
  public let barHeightPx: Int
  /// The `raw` segment (left) and the `preview` segment (right): where each is drawn.
  public let rawSegment, previewSegment: CGRect
  /// Where the path starts.
  public let pathLeftPx: Int
  /// How wide the path may be drawn; 0 when the pane has no room for it.
  public let pathMaxWidthPx: Int
  public let progressHeightPx: Int

  public init(paneWidthPx: Int, cellHeightPx: Int, scale: Double) {
    func px(_ points: Double) -> Int { Int((points * scale).rounded()) }
    barHeightPx = max(0, cellHeightPx)
    progressHeightPx = min(barHeightPx, px(2))
    pathLeftPx = px(12)
    let right = max(0, paneWidthPx - px(10))
    let segmentWidth = min(px(64), max(0, right - px(10)) / 2)
    let rowsAbove = barHeightPx - progressHeightPx
    let inset = min(px(1), rowsAbove / 2)
    let segmentHeight = rowsAbove - 2 * inset
    previewSegment = CGRect(x: right - segmentWidth, y: inset, width: segmentWidth, height: segmentHeight)
    rawSegment = CGRect(x: right - 2 * segmentWidth, y: inset, width: segmentWidth, height: segmentHeight)
    pathMaxWidthPx = max(0, right - 2 * segmentWidth - px(12) - pathLeftPx)
  }

  /// The mode whose segment is at `x` in the bar, or nil. A segment answers along the whole height of the bar, so a
  /// click just above or below its fill still lands.
  public func mode(atX x: Int, y: Int) -> ViewMode? {
    guard (0..<barHeightPx).contains(y) else { return nil }
    let x = CGFloat(x)
    if x >= rawSegment.minX && x < rawSegment.maxX { return .raw }
    if x >= previewSegment.minX && x < previewSegment.maxX { return .preview }
    return nil
  }
}
