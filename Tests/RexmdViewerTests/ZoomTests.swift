import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct ZoomTests {
  @Test func zoomStepsLikeABrowserAndStopsAtTheEnds() {
    #expect(zoom(after: .zoomIn, from: 1) == 1.1)
    #expect(zoom(after: .zoomIn, from: 1.1) == 1.25)
    #expect(zoom(after: .zoomOut, from: 1) == 0.9)
    #expect(zoom(after: .zoomOut, from: 0.67) == 0.5)
    #expect(zoom(after: .zoomOut, from: 0.5) == 0.5)
    #expect(zoom(after: .zoomIn, from: 3) == 3)
    #expect(zoom(after: .reset, from: 2.5) == 1)
    // Between levels: the next level each way.
    #expect(zoom(after: .zoomIn, from: 1.2) == 1.25 && zoom(after: .zoomOut, from: 1.2) == 1.1)
    #expect(zoomLabel(1.25) == "125 %" && zoomLabel(0.67) == "67 %" && zoomLabel(1) == "100 %")
  }

  @Test func zoomKeysAsTheyArrive() {
    var parser = InputParser()
    func command(_ bytes: String) -> ZoomCommand? {
      guard case .key(let key)? = parser.feed(Array(bytes.utf8)).first else { return nil }
      return zoomCommand(key)
    }
    #expect(command("\u{1b}[61;9u") == .zoomIn)       // Cmd-=
    #expect(command("\u{1b}[43;9u") == .zoomIn)       // Cmd-+
    #expect(command("\u{1b}[61:43;10u") == .zoomIn)   // Cmd-Shift-= reporting its shifted key
    #expect(command("\u{1b}[61;10u") == .zoomIn)      // Cmd-Shift-= without it
    #expect(command("\u{1b}[45;9u") == .zoomOut)      // Cmd--
    #expect(command("\u{1b}[48;9u") == .reset)        // Cmd-0
    #expect(command("+") == nil && command("-") == nil && command("0") == nil)
  }

  /// The reader's place, kept by source line, lands on the same line of the page made at the new zoom.
  @MainActor @Test func thePlaceIsKeptAcrossAZoom() {
    let markdown = (1...200).map { "## Heading \($0)\n\nParagraph \($0) with some words that wrap on a narrow page." }
      .joined(separator: "\n\n")
    let document = parseMarkdown(Data(markdown.utf8))
    func page(_ zoom: Double) -> Page {
      let page = Page(
        preview: document, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: 900, scale: 2, zoom: zoom),
        images: NoImagesForZoom(), highlights: HighlightStore())
      page.ensureLayout(throughY: .infinity)
      return page
    }
    let normal = page(1), zoomed = page(1.5)
    let y = normal.y(forSourceLine: 201) + 5
    let place = SourceAnchor.capture(in: normal, atY: y)
    #expect(zoomed.heightPx > normal.heightPx)
    #expect(zoomed.sourceLine(atY: place.y(in: zoomed)) == normal.sourceLine(atY: y))
  }
}

private struct NoImagesForZoom: ImageProviding {
  func image(source: String) -> CGImage? { nil }
}
