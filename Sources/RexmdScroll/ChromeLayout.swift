import CoreGraphics

/// What the viewer shows: the rendered page, or the Markdown source.
public enum ViewMode: Sendable { case preview, raw }

/// `path` with the home folder written `~`: `~/dir/file.md`. A path outside the home folder stays as it is.
///
/// `home` is replaced only when `path` is the home folder or inside it, so `/Users/jx/a.md` keeps its path with a home
/// of `/Users/j`; a trailing slash on `home` is ignored, and an empty `home` or `/` replaces nothing.
public func homeRelativePath(_ path: String, home: String) -> String {
  var home = Substring(home)
  while home.hasSuffix("/") { home = home.dropLast() }
  guard !home.isEmpty else { return path }
  if path == home { return "~" }
  if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
  return path
}

/// `path` as the bar shows it in `maxWidth`, as `width` measures text: home-relative (`homeRelativePath`), and when
/// that is too wide, shortened by the first of these that fits:
///
/// 1. Middle directories collapsed into one `…` component, keeping the start (`~` or `/` and the first directory)
///    and as many directories next to the file as fit: `~/first/…/c/parent/file.md`, then `~/first/…/parent/file.md`.
/// 2. The start dropped too: `…/parent/file.md`, then `…/file.md`, then the file name alone.
/// 3. As the last resort, the file name cut at its end: `long-na…`; empty when not even `…` fits.
///
/// Characters are kept whole as a reader sees them (grapheme clusters), so a flag or an accented letter is never
/// split.
public func displayPath(_ path: String, home: String, maxWidth: Double, width: (String) -> Double) -> String {
  let shown = homeRelativePath(path, home: home)
  func fits(_ text: String) -> Bool { width(text) <= maxWidth }
  if fits(shown) { return shown }
  let parts = shown.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
  let file = parts.last ?? shown
  var candidates: [[String]] = []
  if parts.count >= 2 {
    // The start (`~`, or "" for the root of an absolute path), the directories, the file.
    let start = parts[0], directories = Array(parts.dropFirst().dropLast())
    if directories.count >= 3 {
      for kept in stride(from: directories.count - 2, through: 1, by: -1) {
        candidates.append([start, directories[0], "…"] + directories.suffix(kept) + [file])
      }
    }
    if let parent = directories.last { candidates.append(["…", parent, file]) }
    candidates.append(["…", file])
    candidates.append([file])
  }
  for candidate in candidates.map({ $0.joined(separator: "/") }) where fits(candidate) { return candidate }
  // The file name cut: the most leading characters that fit before a `…`.
  let characters = Array(file)
  func cut(_ count: Int) -> String { String(characters.prefix(count)) + "…" }
  guard fits(cut(0)) else { return "" }
  var low = 0, high = characters.count
  while high - low > 1 {
    let middle = (low + high) / 2
    if fits(cut(middle)) { low = middle } else { high = middle }
  }
  return cut(low)
}

/// `text` as the bar shows a link's destination in `maxWidth`, as `width` measures text. A file path is shortened as
/// `displayPath` does it. Anything else (a URL, `#anchor`) is cut in the middle, `https://exam…/page#top`, keeping about
/// three fifths of the characters kept from its start and the rest from its end; empty when not even `…` fits.
public func displayDestination(_ text: String, maxWidth: Double, width: (String) -> Double) -> String {
  if text.hasPrefix("/") || text.hasPrefix("~") {
    return displayPath(text, home: "", maxWidth: maxWidth, width: width)
  }
  if width(text) <= maxWidth { return text }
  let characters = Array(text)
  func cut(_ kept: Int) -> String {
    let head = (kept * 3 + 4) / 5
    return String(characters.prefix(head)) + "…" + String(characters.suffix(kept - head))
  }
  guard width(cut(0)) <= maxWidth else { return "" }
  var low = 0, high = characters.count
  while high - low > 1 {
    let middle = (low + high) / 2
    if width(cut(middle)) <= maxWidth { low = middle } else { high = middle }
  }
  return cut(low)
}

/// `displayPath(_:home:maxWidth:width:)` counting characters as a reader sees them; empty when `maxCharacters` is not
/// positive.
public func displayPath(_ path: String, home: String, maxCharacters: Int) -> String {
  guard maxCharacters > 0 else { return "" }
  return displayPath(path, home: home, maxWidth: Double(maxCharacters)) { Double($0.count) }
}

/// Where the top bar's parts go, in pane pixels with y growing downward from the pane's top-left corner.
///
/// The bar is `barHeightPoints` (38 pt) tall, or one cell when cells are taller; the page starts right under it,
/// wherever that falls in the cell grid (`barHeightPx(cellHeightPx:scale:)`, the one place the height is decided). The
/// path starts 12 pt from the left and may run to 12 pt before the `[raw | preview]` toggle, sized like a macOS toolbar
/// segmented control: two `segmentWidthPoints` (84 pt) segments, room for a 13 pt label with 16 pt either side,
/// ending 10 pt from the right. The progress strip takes the bottom 2 pt of the bar; the segments are 26 pt tall and
/// centred in the rows above it, 5 pt from their top and bottom (less only in a bar too short for that). In a pane too
/// narrow for the toggle and its margins, the path gets no width and the segments shrink, equally, to fit between a
/// 10 pt left margin and the 10 pt right one; no width is ever negative.
public struct ChromeLayout: Equatable, Sendable {
  /// The bar's height in points.
  public static let barHeightPoints = 38.0
  /// The toggle's height in points: room for its 13 pt labels with padding above and below.
  static let segmentHeightPoints = 26.0
  /// Each segment's width in points.
  static let segmentWidthPoints = 84.0

  /// The bar's height in device pixels for cells `cellHeightPx` tall at `scale`: `barHeightPoints`, or one cell when
  /// that is taller. Everything placed below the bar (the page, the scrollbar's track) starts here.
  public static func barHeightPx(cellHeightPx: Int, scale: Double) -> Int {
    max(max(0, cellHeightPx), Int((barHeightPoints * scale).rounded()))
  }

  public let barHeightPx: Int
  /// The `raw` segment (left) and the `preview` segment (right): where each is drawn.
  public let rawSegment, previewSegment: CGRect
  /// Where the path starts.
  public let pathLeftPx: Int
  /// How wide the path may be drawn; 0 when the pane has no room for it.
  public let pathMaxWidthPx: Int
  public let progressHeightPx: Int
  /// Where the find field goes while find is open, as tall as the toggle; zero-sized when the pane has no room for it.
  /// It is centred in the pane, up to `findWidthPoints` wide, kept 12 pt clear of the toggle and, while the pane is wide
  /// enough, 72 pt clear of the path's start; in a narrower pane it takes the path's room.
  public let findFieldBox: CGRect
  /// How wide the path may be drawn while find is open: up to 12 pt before the field.
  public let findPathMaxWidthPx: Int
  /// The find field's widest width, in points.
  public static let findWidthPoints = 300.0

  public init(paneWidthPx: Int, cellHeightPx: Int, scale: Double) {
    func px(_ points: Double) -> Int { Int((points * scale).rounded()) }
    barHeightPx = Self.barHeightPx(cellHeightPx: cellHeightPx, scale: scale)
    progressHeightPx = min(barHeightPx, px(2))
    pathLeftPx = px(12)
    let right = max(0, paneWidthPx - px(10))
    let segmentWidth = min(px(Self.segmentWidthPoints), max(0, right - px(10)) / 2)
    let rowsAbove = barHeightPx - progressHeightPx
    let segmentHeight = min(px(Self.segmentHeightPoints), rowsAbove)
    let inset = (rowsAbove - segmentHeight) / 2
    previewSegment = CGRect(x: right - segmentWidth, y: inset, width: segmentWidth, height: segmentHeight)
    rawSegment = CGRect(x: right - 2 * segmentWidth, y: inset, width: segmentWidth, height: segmentHeight)
    pathMaxWidthPx = max(0, right - 2 * segmentWidth - px(12) - pathLeftPx)

    let fieldRight = right - 2 * segmentWidth - px(12)
    let withPath = pathLeftPx + px(72)
    let roomWithPath = fieldRight - withPath
    let fieldLeftLimit = roomWithPath >= px(140) ? withPath : pathLeftPx
    let fieldWidth = min(px(Self.findWidthPoints), fieldRight - fieldLeftLimit)
    if fieldWidth >= px(80) {
      let left = max(fieldLeftLimit, min((paneWidthPx - fieldWidth) / 2, fieldRight - fieldWidth))
      findFieldBox = CGRect(x: left, y: inset, width: fieldWidth, height: segmentHeight)
      findPathMaxWidthPx = max(0, left - px(12) - pathLeftPx)
    } else {
      findFieldBox = .zero
      findPathMaxWidthPx = pathMaxWidthPx
    }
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
