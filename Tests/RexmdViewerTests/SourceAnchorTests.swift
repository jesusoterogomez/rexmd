import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdViewer
import Testing

/// Line `n` starts at `margin + (n - 1) * lineHeight`; records how far it was asked to lay out.
@MainActor private final class FakePage: SourceLineMapping {
  let margin: Double, lineHeight: Double
  var laidOutThrough = 0
  var readBeforeLayout = false

  init(margin: Double, lineHeight: Double) {
    self.margin = margin
    self.lineHeight = lineHeight
  }

  func sourceLine(atY y: Double) -> Int { max(1, Int(((y - margin) / lineHeight).rounded(.down)) + 1) }

  func y(forSourceLine line: Int) -> Double {
    if line > laidOutThrough { readBeforeLayout = true }
    return margin + Double(line - 1) * lineHeight
  }

  func ensureLayout(throughSourceLine line: Int) { laidOutThrough = max(laidOutThrough, line) }
}

@MainActor @Suite struct SourceAnchorTests {
  @Test func keepsTheLineAndThePlaceInsideIt() {
    let narrow = FakePage(margin: 50, lineHeight: 10), wide = FakePage(margin: 50, lineHeight: 20)
    let anchor = SourceAnchor.capture(in: narrow, atY: 85)   // line 4 starts at 80; halfway to line 5
    #expect(anchor == SourceAnchor(line: 4, fraction: 0.5))
    #expect(anchor.y(in: wide) == 50 + 60 + 10)
    #expect(!narrow.readBeforeLayout && !wide.readBeforeLayout)
  }

  @Test func anEstimateLaysNothingOut() {
    let page = FakePage(margin: 50, lineHeight: 10)
    let anchor = SourceAnchor(line: 40, fraction: 0.5)
    #expect(anchor.estimatedY(in: page) == 50 + 390 + 5)
    #expect(page.laidOutThrough == 0)
    #expect(anchor.y(in: page) == 50 + 390 + 5)
    #expect(page.laidOutThrough == 41)
  }

  @Test func theTopOfOnePageIsTheTopOfTheOther() {
    let a = FakePage(margin: 56, lineHeight: 10), b = FakePage(margin: 40, lineHeight: 30)
    #expect(SourceAnchor.capture(in: a, atY: 0).y(in: b) == 0)
    // Halfway down the top margin stays halfway down it.
    #expect(SourceAnchor.capture(in: a, atY: 28).y(in: b) == 20)
  }

  @Test func previewAndRawPagesMapThroughSourceLines() {
    let lines = (1...300).map { "Paragraph \($0) with enough words to wrap across the column at least once or twice." }
    let document = parseMarkdown(Data(lines.joined(separator: "\n\n").utf8))
    let metrics = LayoutMetrics(widthPx: 900, scale: 2, zoom: 1)
    let preview = Page(preview: document, theme: .fallbackDark, metrics: metrics, images: NoImages(), highlights: HighlightStore())
    let raw = Page(raw: document, theme: .fallbackDark, metrics: metrics)
    #expect(SourceAnchor.capture(in: preview, atY: 0).y(in: raw) == 0)
    // Paragraph 120 is on source line 239; its position is exact once laid out.
    preview.ensureLayout(throughSourceLine: 239)
    let top = preview.y(forSourceLine: 239)
    let y = SourceAnchor.capture(in: preview, atY: top).y(in: raw)
    #expect(raw.sourceLine(atY: y) == 239)
  }
}

private struct NoImages: ImageProviding {
  func image(source: String) -> CGImage? { nil }
}
