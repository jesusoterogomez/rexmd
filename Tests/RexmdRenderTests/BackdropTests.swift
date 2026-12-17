import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdRender
import Testing

@MainActor @Suite struct BackdropTests {
  static let themes = [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)]

  /// The strip shown above the page while overscroll pulls it down has the page's background colour byte for byte: the
  /// one a tile has where the page is empty (and so the one next to it), not the terminal's own.
  @Test func theStripIsTheColourOfAnEmptyPartOfATile() {
    for (name, theme) in Self.themes {
      let page = Page(
        preview: parseMarkdown(Data("Short.\n".utf8)), theme: theme, metrics: LayoutMetrics(widthPx: 400, scale: 2, zoom: 1),
        images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
      let drawn = tile(page, 0, widthPx: 400)
      // Far below the one line of text: the page's background.
      let offset = (500 * 400 + 200) * 4
      let tilePixel = Array(drawn.bytes[offset..<offset + 4])
      #expect(tilePixel == TileRasterizer.backgroundPixel(of: theme), "\(name)")
      #expect(tilePixel == [theme.background.r, theme.background.g, theme.background.b, 255], "\(name)")

      var strip = [UInt8](repeating: 0, count: 64 * 30 * 4)
      strip.withUnsafeMutableBytes {
        TileRasterizer.fillBackground(of: theme, widthPx: 64, heightPx: 30, into: $0.baseAddress!)
      }
      for pixel in stride(from: 0, to: strip.count, by: 4) {
        #expect(Array(strip[pixel..<pixel + 4]) == tilePixel, "\(name) pixel \(pixel / 4)")
      }
    }
  }

  @Test func theThemesDifferSoTheTestMeansSomething() {
    #expect(TileRasterizer.backgroundPixel(of: .fallbackDark) != TileRasterizer.backgroundPixel(of: .fallbackLight))
  }
}
