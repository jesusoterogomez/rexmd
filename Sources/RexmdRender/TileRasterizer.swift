import CoreGraphics
import Darwin
import RexmdLayout

/// Draws a page as tiles: bands `tileHeightPx` tall and the page's width, numbered from 0 at the top.
public enum TileRasterizer {
  public static let tileHeightPx = 512

  /// Draws tile `index` of `page` into `buffer`, which must hold widthPx * tileHeightPx * 4 bytes. RGBA, opaque. The
  /// tile shows the page's columns from `originX`, `widthPx` of them: all of them by default, or only those anything is
  /// drawn in (`Page.drawnColumns`) for a page much wider than its content column.
  ///
  /// Four bytes per pixel, red first and alpha 255, sRGB; the top row first, `widthPx * 4` bytes per row. Text is
  /// antialiased without font smoothing, whatever the user's preference, so the pixels depend only on the page.
  /// Every byte is written, including below the end of the page, which is the page's background, so a buffer can be
  /// reused.
  /// Lays out the page through the tile's bottom first, as `Page.draw(rect:in:)` does.
  ///
  /// With `isBackgroundFilled`, `buffer` already holds the page's background in every pixel (`fill(_:with:bytes:)`
  /// with `backgroundPattern`, as made ahead of time), and is not filled again; the result is the same, byte for byte.
  @MainActor public static func draw(
    page: Page, index: Int, originX: Int = 0, widthPx: Int, into buffer: UnsafeMutableRawPointer,
    isBackgroundFilled: Bool = false
  ) {
    precondition(widthPx > 0 && index >= 0, "a tile has a positive width and a non-negative index")
    // Flipped so y grows downward from the top, as `Page.draw` expects.
    let context = topDownContext(data: buffer, widthPx: widthPx, heightPx: tileHeightPx)
    let rect = CGRect(x: originX, y: index * tileHeightPx, width: widthPx, height: tileHeightPx)
    page.draw(rect: rect, in: context, fillsBackground: !isBackgroundFilled)
  }

  /// The four bytes of a pixel of the page's background in a tile: red, green, blue, and alpha 255.
  public static func backgroundPixel(of theme: Theme) -> [UInt8] {
    [theme.background.r, theme.background.g, theme.background.b, 255]
  }

  /// `backgroundPixel` as one value for `fill(_:with:bytes:)`.
  public static func backgroundPattern(of theme: Theme) -> UInt32 {
    let pixel = backgroundPixel(of: theme)
    return UInt32(pixel[0]) | UInt32(pixel[1]) << 8 | UInt32(pixel[2]) << 16 | UInt32(pixel[3]) << 24
  }

  /// Fills `bytes` bytes of `buffer` with the four-byte pixel `pattern`, red in its lowest byte.
  public static func fill(_ buffer: UnsafeMutableRawPointer, with pattern: UInt32, bytes: Int) {
    var value = pattern.littleEndian
    memset_pattern4(buffer, &value, bytes)
  }

  /// Fills `buffer`, which must hold `widthPx * heightPx * 4` bytes, with the page's background: the colour a tile has
  /// where the page is empty, byte for byte. The viewer shows it where overscroll pulls the page's top down, so that
  /// strip is the page's colour and not the terminal's, which can differ by a shade.
  public static func fillBackground(of theme: Theme, widthPx: Int, heightPx: Int, into buffer: UnsafeMutableRawPointer) {
    fill(buffer, with: backgroundPattern(of: theme), bytes: widthPx * heightPx * 4)
  }

  /// The tiles a page `pageHeightPx` tall needs; at least one. `Page.heightPx` is an estimate until the page is laid
  /// out whole, so the count can change as layout proceeds.
  public static func tileCount(pageHeightPx: Int) -> Int {
    max(1, (pageHeightPx + tileHeightPx - 1) / tileHeightPx)
  }

  /// Tile indexes whose pixels intersect `rect` (page pixel coordinates).
  ///
  /// Empty for a rect with no area, including one whose width or height is negative, and for one wholly above the
  /// page. Not bounded below by the page's end, whose height the rect does not know.
  public static func tileIndexes(intersecting rect: CGRect) -> Range<Int> {
    guard rect.size.width > 0, rect.size.height > 0 else { return 0..<0 }
    let top = max(0, rect.minY), bottom = rect.maxY
    guard bottom > top else { return 0..<0 }
    let height = CGFloat(tileHeightPx)
    // Clamped before converting, so a huge rect cannot overflow `Int`.
    let limit = CGFloat(Int.max / 2)
    let first = Int(min((top / height).rounded(.down), limit)), end = Int(min((bottom / height).rounded(.up), limit))
    return first..<max(first, end)
  }
}

/// A context drawing into `data`, or into memory of its own when `data` is nil, in the pixel format of tiles: four
/// bytes per pixel, red first, premultiplied alpha, sRGB, the top row first and `widthPx * 4` bytes per row. Its user
/// space has its origin at the top-left corner with y growing downward. Text is antialiased without font smoothing.
func topDownContext(data: UnsafeMutableRawPointer?, widthPx: Int, heightPx: Int) -> CGContext {
  guard
    let context = CGContext(
      data: data, width: widthPx, height: heightPx, bitsPerComponent: 8, bytesPerRow: widthPx * 4,
      space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { preconditionFailure("an 8-bit sRGB RGBA context of \(widthPx)x\(heightPx) px is always supported") }
  // Font smoothing otherwise follows the user's "Use font smoothing when available" preference, and turning it on
  // is ignored when that preference is off, so off is the only setting that gives the same pixels for everyone.
  context.setAllowsFontSmoothing(false)
  context.setShouldSmoothFonts(false)
  context.setAllowsAntialiasing(true)
  context.setShouldAntialias(true)
  // The first row in memory is the context's top; flip so y grows downward from there.
  context.translateBy(x: 0, y: CGFloat(heightPx))
  context.scaleBy(x: 1, y: -1)
  return context
}

/// The colour space of every image drawn here.
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
