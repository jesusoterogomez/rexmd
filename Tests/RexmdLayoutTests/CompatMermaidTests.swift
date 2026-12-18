import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

/// The Mermaid blocks of the compatibility corpus (`Tests/Fixtures/compat/mermaid.md`), and a very large diagram, drawn
/// by the vendored library: each ends in a picture or an error the page can show, never in a wait without end.
@MainActor @Suite(.timeLimit(.minutes(2))) struct CompatMermaidTests {
  private func render(_ source: String, with renderer: WebDiagramRenderer) async -> DiagramResult? {
    var outcome: DiagramResult?
    await OnceWaiter.wait { resume in
      renderer.render(source: source, colors: DiagramColors(.fallbackDark), scale: 2) { result in
        outcome = result
        resume()
      }
    }
    return outcome
  }

  @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "needs a window server"))
  func everyCorpusDiagramIsDrawnOrExplained() async throws {
    let markdown = try Data(contentsOf: fixture("compat/mermaid.md"))
    let sources = MermaidDiagram.sources(in: parseMarkdown(markdown).blocks)
    #expect(sources.count == 5)
    let renderer = WebDiagramRenderer(library: vendoredMermaid)
    var outcomes: [String] = [], messages: [String] = []
    for source in sources {
      switch await render(source, with: renderer) {
      case .image(let image, _)?: outcomes.append(image.width > 0 ? "image" : "empty image")
      case .failed(let message)?:
        outcomes.append(MermaidDiagram.oneLine(message).isEmpty ? "silent failure" : "failed")
        messages.append(MermaidDiagram.oneLine(message))
      case let other: outcomes.append("\(String(describing: other))")
      }
    }
    // The valid diagram and the one whose refused directives are dropped are drawn; the invalid, unknown and empty ones
    // fail with a message.
    #expect(outcomes == ["image", "failed", "failed", "failed", "image"], "\(outcomes); messages: \(messages)")
  }

  @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "needs a window server"))
  func aVeryLargeDiagramEndsInAPictureOrAnError() async {
    let source = "flowchart TD\n" + (1...2_000).map { "  n\($0) --> n\($0 + 1)\n" }.joined()
    let renderer = WebDiagramRenderer(library: vendoredMermaid)
    let started = ContinuousClock.now
    let result = await render(source, with: renderer)
    switch result {
    case .image(let image, _)?: #expect(image.width > 0 && image.height > 0)
    case .failed(let message)?: #expect(!MermaidDiagram.oneLine(message).isEmpty)
    default: Issue.record("no result: \(String(describing: result))")
    }
    // The renderer's own limit, and 5 s (widened on CI) to start WebKit and hand the result back.
    #expect(ContinuousClock.now - started < .seconds(WebDiagramRenderer.timeLimit) + timingLimit(.seconds(5)))
  }
}
