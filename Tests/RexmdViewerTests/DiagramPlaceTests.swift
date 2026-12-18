import CoreGraphics
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdViewer
import Testing

/// Draws every diagram as a blank image `height` points tall.
@MainActor private final class TallRenderer: DiagramRendering {
  let isUsable = true
  let height: CGFloat

  init(height: CGFloat) { self.height = height }

  func render(
    source: String, colors: DiagramColors, scale: CGFloat, completion: @escaping @MainActor (DiagramResult) -> Void
  ) {
    let context = CGContext(
      data: nil, width: 40, height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let result = DiagramResult.image(context.makeImage()!, size: CGSize(width: 20, height: height))
    DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
  }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct DiagramPlaceTests {
  /// A diagram that arrives changes its block's height; the page made again keeps the reader on the same source line,
  /// the same way through it, as for a file change.
  @Test func theReadersPlaceBelowADiagramIsKeptWhenItArrives() async throws {
    let paragraphs = (1...60).map { "Paragraph \($0) with enough words to wrap across the column once or twice at least." }
    let markdown =
      "# Diagram\n\n```mermaid\nflowchart TD\n  A --> B\n```\n\n" + paragraphs.joined(separator: "\n\n") + "\n"
    let document = parseMarkdown(Data(markdown.utf8))
    let store = DiagramStore { TallRenderer(height: 600) }
    let metrics = LayoutMetrics(widthPx: 1000, scale: 2, zoom: 1)
    func makePage() -> Page {
      Page(
        preview: document, theme: .fallbackDark, metrics: metrics, images: NoImagesHere(), highlights: HighlightStore(),
        diagrams: store)
    }
    let before = makePage()
    #expect(before.pendingDiagramCount == 1)
    await OnceWaiter.wait { resume in before.onDiagramsReady = { resume() } }
    let after = makePage()
    #expect(after.pendingDiagramCount == 0)
    before.ensureLayout(throughY: .infinity)
    after.ensureLayout(throughY: .infinity)
    // Partway through the paragraph on line 40.
    let y = before.y(forSourceLine: 40) + 10
    let place = SourceAnchor.capture(in: before, atY: y)
    let kept = place.y(in: after)
    // The diagram is taller than its code, so the same text is lower on the new page, and still the same line.
    #expect(kept > y + 500)
    #expect(after.sourceLine(atY: kept) == 40)
    #expect(abs((kept - after.y(forSourceLine: 40)) - 10) < 1)
  }
}

private struct NoImagesHere: ImageProviding {
  func image(source: String) -> CGImage? { nil }
}
