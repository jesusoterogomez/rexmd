import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdRender
import Testing

/// Tiles of a wide pane cover only the page's drawn columns (`Page.drawnColumns`); the rest shows the page's background
/// from another image. So nothing may be drawn outside those columns, and a tile of them must match those columns of
/// the whole-width tile.
@MainActor @Suite struct TileColumnsTests {
  static let widthPx = 4560

  @Test(.timeLimit(.minutes(1))) func nothingIsDrawnOutsideTheDrawnColumns() async throws {
    let page = try await settledSamplePage(theme: .fallbackDark, widthPx: Self.widthPx)
    let columns = page.drawnColumns
    #expect(columns.count < Self.widthPx / 2)
    // A selection over everything draws across whole lines too.
    for selection in [nil, NSRange(location: 0, length: 100_000)] {
      page.selection = selection
      for index in 0..<TileRasterizer.tileCount(pageHeightPx: page.heightPx) {
        var whole = [UInt8](repeating: 0, count: Self.widthPx * TileRasterizer.tileHeightPx * 4)
        whole.withUnsafeMutableBytes {
          TileRasterizer.draw(page: page, index: index, widthPx: Self.widthPx, into: $0.baseAddress!)
        }
        let background = Theme.fallbackDark.background
        var outside = 0
        for y in 0..<TileRasterizer.tileHeightPx {
          for x in 0..<Self.widthPx where !columns.contains(x) {
            let at = (y * Self.widthPx + x) * 4
            if whole[at] != background.r || whole[at + 1] != background.g || whole[at + 2] != background.b {
              outside += 1
            }
          }
        }
        #expect(outside == 0, "tile \(index), selection \(String(describing: selection))")
      }
    }
  }

  /// A raw page of lines shorter than the pane draws nothing right of its widest line, line numbers, headings,
  /// punctuation of the font and a selection of everything included.
  @Test func aRawPageDrawsNothingRightOfItsWidestLine() {
    // Characters of other fonts and widths (symbols, CJK, emoji, a combining mark, a control character) make lines
    // that are measured; some are the widest.
    let others = "▲ ▼ ✕ ✨ ⌘ 漢字 🙂 e\u{301} \u{7} "
    let lines = (1...120).map { n in
      n % 11 == 0 ? "## \(others)\(String(repeating: others, count: n / 30))"
        : n % 7 == 0 ? "## Heading \(n) — “quoted”"
        : "\t- item \(n): café, naïve, Ωμέγα \(String(repeating: "w", count: n % 40))"
    }
    let page = Page(
      raw: parseMarkdown(Data(lines.joined(separator: "\n").utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: Self.widthPx, scale: 2, zoom: 1))
    page.ensureLayout(throughY: .infinity)
    let columns = page.drawnColumns
    #expect(columns.lowerBound == 0 && columns.count < Self.widthPx / 2)
    let background = Theme.fallbackDark.background
    for selection in [nil, NSRange(location: 0, length: 100_000)] {
      page.selection = selection
      var lastColumnDrawn = 0
      for index in 0..<TileRasterizer.tileCount(pageHeightPx: page.heightPx) {
        var whole = [UInt8](repeating: 0, count: Self.widthPx * TileRasterizer.tileHeightPx * 4)
        whole.withUnsafeMutableBytes {
          TileRasterizer.draw(page: page, index: index, widthPx: Self.widthPx, into: $0.baseAddress!)
        }
        var outside = 0
        for y in 0..<TileRasterizer.tileHeightPx {
          for x in 0..<Self.widthPx {
            let at = (y * Self.widthPx + x) * 4
            guard whole[at] != background.r || whole[at + 1] != background.g || whole[at + 2] != background.b else {
              continue
            }
            lastColumnDrawn = max(lastColumnDrawn, x)
            if !columns.contains(x) { outside += 1 }
          }
        }
        #expect(outside == 0, "tile \(index), selection \(String(describing: selection))")
      }
      // The columns end close to what is drawn: the widest line, a selection's end mark and the right margin.
      #expect(columns.upperBound - lastColumnDrawn < 80, "selection \(String(describing: selection))")
    }
  }

  @Test(.timeLimit(.minutes(1))) func aTileOfTheDrawnColumnsMatchesThoseColumnsOfTheWholeTile() async throws {
    let page = try await settledSamplePage(theme: .fallbackDark, widthPx: Self.widthPx)
    let columns = page.drawnColumns
    page.selection = NSRange(location: 10, length: 300)
    for index in 0..<TileRasterizer.tileCount(pageHeightPx: page.heightPx) {
      var whole = [UInt8](repeating: 0, count: Self.widthPx * TileRasterizer.tileHeightPx * 4)
      whole.withUnsafeMutableBytes {
        TileRasterizer.draw(page: page, index: index, widthPx: Self.widthPx, into: $0.baseAddress!)
      }
      var part = [UInt8](repeating: 0x7F, count: columns.count * TileRasterizer.tileHeightPx * 4)
      part.withUnsafeMutableBytes {
        TileRasterizer.draw(
          page: page, index: index, originX: columns.lowerBound, widthPx: columns.count, into: $0.baseAddress!)
      }
      var expected: [UInt8] = []
      for y in 0..<TileRasterizer.tileHeightPx {
        let row = (y * Self.widthPx + columns.lowerBound) * 4
        expected += whole[row..<(row + columns.count * 4)]
      }
      expectAlike(part, expected, "tile \(index)")
      // Rows redrawn in place come out the same too.
      var patched = part
      patched.withUnsafeMutableBytes {
        TileRasterizer.drawRows(
          40..<300, page: page, index: index, originX: columns.lowerBound, widthPx: columns.count,
          into: $0.baseAddress!)
      }
      expectAlike(patched, part, "tile \(index), rows redrawn")
    }
  }

  /// Glyph antialiasing can round a channel by one level differently in another context: allows that, nothing more,
  /// and only on a few pixels (as `TileBandTests` does).
  private func expectAlike(_ a: [UInt8], _ b: [UInt8], _ note: String) {
    guard a != b else { return }
    #expect(a.count == b.count, "\(note): sizes differ")
    let deltas = zip(a, b).map { abs(Int($0) - Int($1)) }
    let off = deltas.filter { $0 > 0 }.count
    #expect((deltas.max() ?? 0) <= 2 && off < 100, "\(note): \(off) channels differ, by up to \(deltas.max() ?? 0)")
  }
}
