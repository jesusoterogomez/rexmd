import AppKit
import CoreGraphics
import Foundation
import ImageIO
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing
import UniformTypeIdentifiers

/// Draws every diagram as a solid image of `size` points at the asked scale, or fails with `error` for sources that
/// contain "fail", completing on the main queue as a real renderer does.
@MainActor private final class FakeRenderer: DiagramRendering {
  var isUsable = true
  var renders: [(source: String, colors: DiagramColors, scale: CGFloat)] = []
  var size = CGSize(width: 200, height: 100)
  var error = "Error at line 2, column 6: Expected a node id\n2 |  A-->\n  |      ^"
  static let fill = RGB(r: 250, g: 20, b: 140)
  /// The colour of the picture's rightmost `edgePx` pixels, so a test can tell which part of a wide one shows.
  nonisolated static let edge = RGB(r: 20, g: 200, b: 90)
  nonisolated static let edgePx = 40

  func render(
    source: String, colors: DiagramColors, scale: CGFloat, completion: @escaping @MainActor (DiagramResult) -> Void
  ) {
    renders.append((source, colors, scale))
    let result: DiagramResult =
      source.contains("fail")
      ? .failed(error)
      : .image(solidImage(width: Int(size.width * scale), height: Int(size.height * scale), Self.fill), size: size)
    DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
  }
}

/// Draws nothing until `finish()`, which completes the render in hand with a small picture.
@MainActor private final class HeldRenderer: DiagramRendering {
  var isUsable = true
  private var completion: (@MainActor (DiagramResult) -> Void)?

  func render(
    source: String, colors: DiagramColors, scale: CGFloat, completion: @escaping @MainActor (DiagramResult) -> Void
  ) {
    self.completion = completion
  }

  func finish() {
    let completion = completion
    self.completion = nil
    completion?(.image(solidImage(width: 4, height: 2, FakeRenderer.fill), size: CGSize(width: 2, height: 1)))
  }
}

/// A picture in `color`, its rightmost `FakeRenderer.edgePx` pixels in `FakeRenderer.edge`.
private func solidImage(width: Int, height: Int, _ color: RGB) -> CGImage {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setFillColor(color.cgColor)
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  context.setFillColor(FakeRenderer.edge.cgColor)
  context.fill(CGRect(x: width - FakeRenderer.edgePx, y: 0, width: FakeRenderer.edgePx, height: height))
  return context.makeImage()!
}

/// A preview page of `markdown` in `theme` at scale 2, drawing its diagrams from `diagrams`.
@MainActor private func diagramPage(
  _ markdown: String, diagrams: DiagramStore, theme: Theme = .fallbackDark, widthPx: Int = 1200, zoom: Double = 1
) -> Page {
  Page(
    preview: parseMarkdown(Data(markdown.utf8)), theme: theme,
    metrics: LayoutMetrics(widthPx: widthPx, scale: 2, zoom: zoom), images: NoImages(), highlights: HighlightStore(),
    diagrams: diagrams)
}

/// The boxes `page` shows for diagrams waiting to be drawn, in page order.
@MainActor private func placeholders(in page: Page) -> [DiagramPlaceholderCell] {
  var cells: [DiagramPlaceholderCell] = []
  page.storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: page.storage.length)) { value, _, _ in
    if let cell = (value as? NSTextAttachment)?.attachmentCell as? DiagramPlaceholderCell { cells.append(cell) }
  }
  return cells
}

/// Waits for `page`'s `onDiagramsReady`.
@MainActor private func waitForDiagrams(_ page: Page) async {
  await OnceWaiter.wait { resume in page.onDiagramsReady = { resume() } }
}

private let flowchart = """
  # Title

  ```mermaid
  flowchart LR
    A --> B
  ```

  After.
  """

@MainActor @Suite(.timeLimit(.minutes(1))) struct DiagramTests {
  // MARK: Detection

  @Test func mermaidBlocksAreFoundWhateverTheCaseOrExtraWords() {
    for info in ["mermaid", "Mermaid", "MERMAID", "mermaid title=\"Flow\"", "Mermaid {.wide}"] {
      let blocks = parseMarkdown(Data("```\(info)\ngraph TD\n```\n".utf8)).blocks
      #expect(MermaidDiagram.containsDiagram(blocks), "\(info)")
    }
    for info in ["", "mermaidjs", "js", "text mermaid"] {
      let blocks = parseMarkdown(Data("```\(info)\ngraph TD\n```\n".utf8)).blocks
      #expect(!MermaidDiagram.containsDiagram(blocks), "\(info)")
    }
  }

  @Test func mermaidBlocksInsideListsQuotesAndFootnotesAreFound() {
    for markdown in [
      "- item\n\n  ```mermaid\n  graph TD\n  ```\n",
      "> ```mermaid\n> graph TD\n> ```\n",
      "> [!NOTE]\n> ```mermaid\n> graph TD\n> ```\n",
      "Text[^1]\n\n[^1]: Note\n\n    ```mermaid\n    graph TD\n    ```\n",
    ] {
      #expect(MermaidDiagram.containsDiagram(parseMarkdown(Data(markdown.utf8)).blocks), "\(markdown)")
    }
  }

  // MARK: Nothing starts without a diagram

  @Test func aDocumentWithoutDiagramsMakesNoRenderer() async {
    var made = 0
    let store = DiagramStore { made += 1; return FakeRenderer() }
    let page = diagramPage("# Code\n\n```swift\nlet a = 1\n```\n\n```\nplain\n```\n", diagrams: store)
    page.ensureLayout(throughY: .infinity)
    // Any request would be answered on the main queue.
    await OnceWaiter.wait { resume in DispatchQueue.main.async { resume() } }
    #expect(made == 0 && store.renderersMade == 0 && !store.hasRenderer && page.pendingDiagramCount == 0)
  }

  @Test func aDiagramMakesOneRendererAndShowsAPlaceholderUntilDrawn() async {
    let renderer = FakeRenderer()
    var made = 0
    let store = DiagramStore { made += 1; return renderer }
    let page = diagramPage(flowchart, diagrams: store)
    #expect(!page.storage.string.contains("A --> B") && page.images.isEmpty && page.pendingDiagramCount == 1)
    #expect(placeholders(in: page).count == 1)
    await waitForDiagrams(page)
    #expect(made == 1 && store.renderersMade == 1 && renderer.renders.count == 1 && page.pendingDiagramCount == 0)
    // The source is the block's text, without the fence.
    #expect(renderer.renders.first?.source == "flowchart LR\n  A --> B")
  }

  // MARK: Waiting to be drawn

  @Test func aDiagramWaitingToBeDrawnIsAnEmptyBoxOfTheEstimatedSizeWithNoSourceDrawn() throws {
    let store = DiagramStore { FakeRenderer() }
    // Nothing else on the page: text's anti-aliased edges could match the box's colour.
    let markdown = "```mermaid\nflowchart TD\n  A[Alpha] --> B[Beta]\n  B --> C[Gamma]\n```\n"
    let page = diagramPage(markdown, diagrams: store)
    let cell = try #require(placeholders(in: page).first)
    // The estimate in points at the page's 2 pixels per point, no wider than the column.
    let estimate = MermaidDiagram.estimatedSize(of: "flowchart TD\n  A[Alpha] --> B[Beta]\n  B --> C[Gamma]")
    let typography = Typography(metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))
    #expect(cell.cellSize().height == (estimate.height * 2).rounded(.down))
    #expect(cell.cellSize().width == min((estimate.width * 2).rounded(.down), typography.contentWidth))
    #expect(!page.storage.string.contains("Alpha") && !page.storage.string.contains("-->"))
    // Drawn, the box is the code background and nothing else: no text in the foreground or the muted colour.
    let ctx = drawWhole(page)
    let box = try #require(rows(of: Theme.fallbackDark.codeBackground, in: ctx))
    #expect(box.count >= Int(cell.cellSize().height) - 2 && box.count <= Int(cell.cellSize().height))
    let band = box.lowerBound..<(box.upperBound + 1)
    #expect(columns(of: Theme.fallbackDark.foreground, in: ctx, rows: band) == nil)
    #expect(columns(of: Theme.fallbackDark.muted, in: ctx, rows: band) == nil)
    // The page knows where the box is.
    let rect = try #require(page.pendingDiagramRects().first)
    #expect(rect.size == cell.cellSize() && Int(rect.minY) == box.lowerBound)
    let left = try #require(columns(of: Theme.fallbackDark.codeBackground, in: ctx, rows: band))
    #expect(abs(Int(rect.minX) - left.lowerBound) <= 1)
    // It is no code block: nothing to copy or scroll, no diagram to open.
    #expect(page.codeBlockText(0) == nil && !page.isDiagram(0))
    // It is a diagram to the swipe guard all the same, while the band reaches it.
    #expect(page.swipeTargetRects(fromY: 0, toY: Double(rect.maxY)) == [rect])
    #expect(page.swipeTargetRects(fromY: Double(rect.maxY) + 1, toY: Double(rect.maxY) + 100).isEmpty)
  }

  @Test func aDiagramWaitingAtANewZoomKeepsItsDrawnSizeSoNothingMoves() async throws {
    let store = DiagramStore { FakeRenderer() }
    await waitForDiagrams(diagramPage(flowchart, diagrams: store))
    // 200 x 100 points, known from the drawing at zoom 1: at zoom 1.25 (2.5 pixels per point) it waits in a box of its
    // final size.
    let waiting = diagramPage(flowchart, diagrams: store, zoom: 1.25)
    let cell = try #require(placeholders(in: waiting).first)
    #expect(cell.cellSize() == CGSize(width: 500, height: 250))
    waiting.ensureLayout(throughY: .infinity)
    await waitForDiagrams(waiting)
    let drawn = diagramPage(flowchart, diagrams: store, zoom: 1.25)
    drawn.ensureLayout(throughY: .infinity)
    #expect(drawn.images.count == 1 && drawn.heightPx == waiting.heightPx)
  }

  @Test func aDiagramThatFailsAfterWaitingShowsItsSourceAndError() async {
    let source = "```mermaid\nflowchart LR\n A--> fail\n```\n"
    let store = DiagramStore { FakeRenderer() }
    let waiting = diagramPage(source, diagrams: store)
    #expect(!waiting.storage.string.contains("A--> fail"))
    await waitForDiagrams(waiting)
    #expect(diagramPage(source, diagrams: store).storage.string.contains("A--> fail\nMermaid diagram: Error"))
  }

  // MARK: Drawn diagrams

  @Test func aDrawnDiagramIsAnImageCentredInTheColumn() async throws {
    let store = DiagramStore { FakeRenderer() }
    await waitForDiagrams(diagramPage(flowchart, diagrams: store))
    let page = diagramPage(flowchart, diagrams: store)
    #expect(!page.storage.string.contains("A --> B") && page.images.count == 1 && page.pendingDiagramCount == 0)
    let ctx = await drawWholeWithImages(page)
    // 200 x 100 points at scale 2.
    let rows = try #require(rows(of: FakeRenderer.fill, in: ctx))
    #expect(rows.count == 200)
    let band = rows.lowerBound..<rows.upperBound
    let left = try #require(columns(of: FakeRenderer.fill, in: ctx, rows: band))
    let right = try #require(columns(of: FakeRenderer.edge, in: ctx, rows: band))
    #expect(right.upperBound - left.lowerBound + 1 == 400)
    let typography = Typography(metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))
    let centre = typography.contentX + typography.contentWidth / 2
    #expect(abs(CGFloat(left.lowerBound + right.upperBound + 1) / 2 - centre) <= 1)
    // It fits, so it does not scroll; it is a diagram block with no code to copy.
    let block = try #require(page.diagramBlock(atX: Double(centre), y: Double(rows.lowerBound + 10)))
    #expect(page.isDiagram(block) && page.codeBlockText(block) == nil)
    #expect(page.scrollableCodeBlock(atX: Double(centre), y: Double(rows.lowerBound + 10)) == nil)
    #expect(page.codeBlockBox(block) == CGRect(x: left.lowerBound, y: rows.lowerBound, width: 400, height: 200))
    // A diagram that fits is a swipe target all the same: a click opens it in the diagram viewer.
    #expect(page.swipeTargetRects(fromY: 0, toY: Double(page.heightPx)) == [page.codeBlockBox(block)!])
  }

  @Test func aWideDiagramKeepsItsNaturalSizeAndScrollsSidewaysInTheColumn() async throws {
    let renderer = FakeRenderer()
    renderer.size = CGSize(width: 2_000, height: 100)
    let store = DiagramStore { renderer }
    await waitForDiagrams(diagramPage(flowchart, diagrams: store))
    let page = diagramPage(flowchart, diagrams: store)
    let typography = Typography(metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))
    let cell = try #require(page.images.first)
    #expect(cell.cellSize() == CGSize(width: 4_000, height: 200))
    var ctx = await drawWholeWithImages(page)
    let rows = try #require(rows(of: FakeRenderer.fill, in: ctx))
    #expect(rows.count == 200)
    let band = rows.lowerBound..<rows.upperBound
    // It starts at the column's left edge and is cut off at its right edge; its right end is out of sight.
    let columnLeft = Int(typography.contentX), columnRight = Int(typography.contentX + typography.contentWidth)
    #expect(columns(of: FakeRenderer.fill, in: ctx, rows: band) == columnLeft...(columnRight - 1))
    #expect(columns(of: FakeRenderer.edge, in: ctx, rows: band) == nil)

    let y = Double(rows.lowerBound + 50)
    let block = try #require(page.scrollableCodeBlock(atX: Double(columnLeft + 100), y: y))
    #expect(page.isDiagram(block) && page.diagramBlock(atX: Double(columnLeft + 100), y: y) == block)
    #expect(page.codeBlockBox(block) == CGRect(x: columnLeft, y: rows.lowerBound, width: columnRight - columnLeft, height: 200))
    // Held to its range at both ends: the picture's overhang past the column.
    #expect(page.scrollCodeBlock(block, byPx: -50).isEmpty && page.codeBlockOffsetPx(block) == 0)
    let range = Double(4_000 - (columnRight - columnLeft))
    #expect(!page.scrollCodeBlock(block, byPx: 1_000_000).isEmpty)
    #expect(page.codeBlockOffsetPx(block) == range)
    ctx = drawWhole(page)
    #expect(columns(of: FakeRenderer.edge, in: ctx, rows: band) == (columnRight - FakeRenderer.edgePx)...(columnRight - 1))
    // Its box, where the expand button goes, stays the column however far it is scrolled.
    #expect(page.codeBlockBox(block) == CGRect(x: columnLeft, y: rows.lowerBound, width: columnRight - columnLeft, height: 200))
    // The indicator shows over its bottom edge while it scrolls.
    #expect(!page.showCodeIndicator(block, step: 3).isEmpty)
  }

  @Test func aWideDiagramsSidewaysOffsetIsKeptOnAnotherPageApartFromCodeWithTheSameText() async throws {
    let renderer = FakeRenderer()
    renderer.size = CGSize(width: 2_000, height: 100)
    let store = DiagramStore { renderer }
    // The same text as a plain code block above the diagram.
    let markdown = "```\nflowchart LR\n  A --> B\n```\n\n" + flowchart
    await waitForDiagrams(diagramPage(markdown, diagrams: store))
    let page = diagramPage(markdown, diagrams: store)
    page.ensureLayout(throughY: .infinity)
    let diagram = try #require((0..<10).first { page.isDiagram($0) })
    _ = page.scrollCodeBlock(diagram, byPx: 500)
    let next = diagramPage(markdown, diagrams: store, widthPx: 900)
    next.restoreCodeScrollPositions(page.codeScrollPositions)
    next.ensureLayout(throughY: .infinity)
    #expect(next.codeBlockOffsetPx(diagram) == 500 && next.codeBlockOffsetPx(0) == 0)
  }

  @Test func diagramPicturesAndSourcesAreNumberedInDocumentOrder() async throws {
    let markdown = "```mermaid\ngraph TD\n  A-->fail\n```\n\n> ```mermaid\n> graph TD\n>   C-->D\n> ```\n"
    #expect(MermaidDiagram.sources(in: parseMarkdown(Data(markdown.utf8)).blocks) == ["graph TD\n  A-->fail", "graph TD\n  C-->D"])
    let store = DiagramStore { FakeRenderer() }
    await waitForDiagrams(diagramPage(markdown, diagrams: store))
    let page = diagramPage(markdown, diagrams: store)
    page.ensureLayout(throughY: .infinity)
    // The first fails and shows as code, so the drawn one is the second.
    let block = try #require((0..<10).first { page.isDiagram($0) })
    let picture = try #require(page.diagramPicture(block))
    #expect(picture.ordinal == 1 && picture.source == "graph TD\n  C-->D" && picture.scale == 2)
    #expect(picture.naturalSize == CGSize(width: 200, height: 100) && picture.image.width == 400)
  }

  @Test func theViewersPicturesAreKeptApartFromThePagesDiagrams() async {
    let renderer = FakeRenderer()
    let store = DiagramStore { renderer }
    let owner = HighlightOwner()
    await OnceWaiter.wait { resume in
      store.requestPicture(source: "graph TD", theme: .fallbackDark, scale: 4, owner: owner) { resume() }
    }
    #expect(store.picture(source: "graph TD", theme: .fallbackDark, scale: 4)?.image.width == 800)
    // More than the viewer keeps: the oldest goes.
    for scale in [5, 6, 7, 8] as [CGFloat] {
      await OnceWaiter.wait { resume in
        store.requestPicture(source: "graph TD", theme: .fallbackDark, scale: scale, owner: owner) { resume() }
      }
    }
    #expect(store.picture(source: "graph TD", theme: .fallbackDark, scale: 4) == nil)
    #expect(store.picture(source: "graph TD", theme: .fallbackDark, scale: 8) != nil)
    // A request whose owner is gone before its turn is not drawn.
    let before = renderer.renders.count
    do {
      let gone = HighlightOwner()
      store.requestPicture(source: "graph LR", theme: .fallbackDark, scale: 2, owner: gone) {}
      store.requestPicture(source: "graph RL", theme: .fallbackDark, scale: 2, owner: gone) {}
    }
    await OnceWaiter.wait { resume in DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { resume() } }
    #expect(renderer.renders.count == before + 1)
  }

  @Test func aDiagramIsAnImageForFindAndShowsAsSourceInTheRawPage() async {
    let store = DiagramStore { FakeRenderer() }
    await waitForDiagrams(diagramPage(flowchart, diagrams: store))
    let page = diagramPage(flowchart, diagrams: store)
    page.ensureLayout(throughY: .infinity)
    #expect(page.storage.string.contains("\u{FFFC}"))
    let raw = rawPage(flowchart)
    raw.ensureLayout(throughY: .infinity)
    #expect(raw.storage.string.contains("A --> B"))
  }

  // MARK: Cache

  @Test func resultsAreKeptBySourceColoursAndScale() async {
    let renderer = FakeRenderer()
    let store = DiagramStore { renderer }
    await waitForDiagrams(diagramPage(flowchart, diagrams: store))
    // The same source, colours and scale: a reload or a new width draws nothing again.
    for widthPx in [1200, 900] {
      let page = diagramPage(flowchart, diagrams: store, widthPx: widthPx)
      #expect(page.images.count == 1 && page.pendingDiagramCount == 0)
    }
    #expect(renderer.renders.count == 1)
    // Another theme and another zoom are drawn again.
    await waitForDiagrams(diagramPage(flowchart, diagrams: store, theme: .fallbackLight))
    await waitForDiagrams(diagramPage(flowchart, diagrams: store, zoom: 1.25))
    #expect(renderer.renders.count == 3)
    #expect(renderer.renders[1].colors == DiagramColors(.fallbackLight) && renderer.renders[1].colors != renderer.renders[0].colors)
    #expect(renderer.renders[0].scale == 2 && renderer.renders[2].scale == 2.5)
    // Another source is drawn too.
    await waitForDiagrams(diagramPage(flowchart.replacingOccurrences(of: "A --> B", with: "A --> C"), diagrams: store))
    #expect(renderer.renders.count == 4)
  }

  @Test func twoPagesAskingForOneDiagramDrawItOnce() async {
    let renderer = FakeRenderer()
    let store = DiagramStore { renderer }
    let first = diagramPage(flowchart, diagrams: store), second = diagramPage(flowchart, diagrams: store)
    #expect(first.pendingDiagramCount == 1 && second.pendingDiagramCount == 1)
    // Both are told in the same turn of the main queue.
    await waitForDiagrams(first)
    #expect(second.pendingDiagramCount == 0 && renderer.renders.count == 1)
  }

  @Test func aDiagramWhosePagesAreGoneIsNotDrawn() async {
    let renderer = FakeRenderer()
    let store = DiagramStore { renderer }
    // The first is drawn at once; the second waits behind it, and its page is gone before its turn.
    let page = diagramPage(flowchart, diagrams: store)
    do { _ = diagramPage(flowchart.replacingOccurrences(of: "A --> B", with: "A --> C"), diagrams: store) }
    await waitForDiagrams(page)
    await OnceWaiter.wait { resume in DispatchQueue.main.async { resume() } }
    #expect(renderer.renders.map(\.source) == ["flowchart LR\n  A --> B"])
  }

  // MARK: Not drawn

  @Test func aMissingLibraryLeavesTheCodeWithANote() async {
    var made = 0
    let store = DiagramStore { made += 1; return nil }
    await waitForDiagrams(diagramPage(flowchart, diagrams: store))
    let page = diagramPage(flowchart, diagrams: store)
    #expect(page.storage.string.contains("A --> B\nMermaid diagram: renderer not installed\n"))
    #expect(page.images.isEmpty && page.pendingDiagramCount == 0)
    // Looked for once.
    _ = diagramPage(flowchart.replacingOccurrences(of: "A --> B", with: "A --> C"), diagrams: store)
    #expect(made == 1 && store.renderersMade == 0)
  }

  @Test func theLibraryIsLookedForBesideTheExecutableThenInstalled() throws {
    let places = MermaidLibrary.candidates(
      executable: URL(fileURLWithPath: "/opt/bin/rexmd"), home: URL(fileURLWithPath: "/Users/someone"))
    #expect(
      places.map(\.path) == [
        "/opt/bin/rexmd-handler.app/Contents/Resources/mermaid.min.js",
        "/Users/someone/Library/Application Support/rexmd/rexmd-handler.app/Contents/Resources/mermaid.min.js",
      ])
    #expect(MermaidLibrary.locate(in: places) == nil)
    #expect(MermaidLibrary.candidates(executable: nil, home: URL(fileURLWithPath: "/Users/someone")).count == 1)
  }

  @Test func theLibraryIsFoundBesideTheRealExecutableThroughSymlinks() throws {
    // Homebrew's layout: prefix/bin/rexmd links to the keg's bin/rexmd, which links to libexec/rexmd beside the app.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-mermaid-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let keg = root.appendingPathComponent("Cellar/rexmd/1.0")
    let resources = keg.appendingPathComponent("libexec/rexmd-handler.app/Contents/Resources")
    for directory in [resources, keg.appendingPathComponent("bin"), root.appendingPathComponent("bin")] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    FileManager.default.createFile(atPath: keg.appendingPathComponent("libexec/rexmd").path, contents: Data())
    let library = resources.appendingPathComponent("mermaid.min.js")
    try Data("mermaid".utf8).write(to: library)
    try FileManager.default.createSymbolicLink(
      atPath: keg.appendingPathComponent("bin/rexmd").path, withDestinationPath: "../libexec/rexmd")
    let linked = root.appendingPathComponent("bin/rexmd")
    try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: "../Cellar/rexmd/1.0/bin/rexmd")

    let found = MermaidLibrary.locate(
      in: MermaidLibrary.candidates(executable: linked, home: root.appendingPathComponent("home")))
    #expect(found?.resolvingSymlinksInPath().path == library.resolvingSymlinksInPath().path)
  }

  @Test func aDiagramThatFailsLeavesTheCodeWithItsErrorOnOneLine() async {
    let source = "```mermaid\nflowchart LR\n A--> fail\n```\n\nAfter.\n"
    let store = DiagramStore { FakeRenderer() }
    await waitForDiagrams(diagramPage(source, diagrams: store))
    let page = diagramPage(source, diagrams: store)
    #expect(
      page.storage.string.contains("A--> fail\nMermaid diagram: Error at line 2, column 6: Expected a node id\nAfter."))
  }

  @Test func errorsAreTrimmedToOneLine() {
    #expect(MermaidDiagram.oneLine("\n  Parse error on line 3:  \n...A-->\n---^") == "Parse error on line 3:")
    #expect(MermaidDiagram.oneLine("   \n") == "could not be drawn")
    let long = MermaidDiagram.oneLine(String(repeating: "word ", count: 100))
    #expect(long.count == MermaidDiagram.maximumMessageLength && long.hasSuffix("…"))
    #expect(MermaidDiagram.note(for: .unavailable) == "Mermaid diagram: renderer not installed")
    #expect(MermaidDiagram.note(for: .failed("Lexical error\nmore")) == "Mermaid diagram: Lexical error")
  }

  // MARK: Releasing the renderer

  @Test func theRendererIsLetGoWhenAskedAndMadeAgainForTheNextDiagram() async {
    let store = DiagramStore { FakeRenderer() }
    await waitForDiagrams(diagramPage(flowchart, diagrams: store))
    #expect(store.hasRenderer)
    store.releaseRenderer()
    #expect(!store.hasRenderer)
    await waitForDiagrams(diagramPage(flowchart.replacingOccurrences(of: "A --> B", with: "A --> C"), diagrams: store))
    #expect(store.hasRenderer && store.renderersMade == 2)
  }

  @Test func theRendererIsLetGoTwentySecondsAfterItsLastDiagramButNeverWhileDrawing() async {
    #expect(DiagramStore.idleRelease == 20)
    // The store's timer, run by hand: each call is a delay and what runs after it.
    var timers: [(delay: TimeInterval, run: @MainActor () -> Void)] = []
    var renderers: [HeldRenderer] = []
    let store = DiagramStore(after: { delay, run in timers.append((delay, run)) }) {
      renderers.append(HeldRenderer())
      return renderers.last
    }
    store.request(DiagramKey(source: "graph TD", colors: DiagramColors(.fallbackDark), scale: 2), owner: nil) {}
    #expect(store.hasRenderer && renderers.count == 1)
    // No timer while it draws; the 20 s start once it has finished.
    #expect(timers.isEmpty)
    renderers[0].finish()
    await OnceWaiter.wait { resume in DispatchQueue.main.async { resume() } }
    #expect(timers.map(\.delay) == [20])
    // Another diagram asked for before the 20 s are up: the timer goes off while it is drawn and does nothing.
    store.request(DiagramKey(source: "graph LR", colors: DiagramColors(.fallbackDark), scale: 2), owner: nil) {}
    timers.removeFirst().run()
    #expect(store.hasRenderer && renderers.count == 1)
    renderers[0].finish()
    await OnceWaiter.wait { resume in DispatchQueue.main.async { resume() } }
    // 20 s with nothing asked for: let go.
    #expect(timers.count == 1)
    timers.removeFirst().run()
    #expect(!store.hasRenderer)
    // Asked again: a new one.
    store.request(DiagramKey(source: "graph RL", colors: DiagramColors(.fallbackDark), scale: 2), owner: nil) {}
    #expect(store.hasRenderer && renderers.count == 2)
  }

  @Test func theRendererIsLetGoWhenIdle() async {
    let store = DiagramStore(idleRelease: 0.05) { FakeRenderer() }
    await waitForDiagrams(diagramPage(flowchart, diagrams: store))
    await OnceWaiter.wait { resume in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { resume() } }
    #expect(!store.hasRenderer && store.renderersMade == 1)
  }

  // MARK: A real render

  /// A data store kept in memory only, so WebKit's networking process ends with the web view.
  @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "needs a window server"))
  func theWebViewKeepsNoDataOnDisk() async throws {
    #expect(WebKitRuntime.load())
    var made: NSObject?
    await OnceWaiter.wait { resume in
      WebKitRuntime.makeWebView { webView, _ in
        made = webView
        resume()
      }
    }
    let webView = try #require(made)
    #expect(webView.value(forKeyPath: "configuration.websiteDataStore.persistent") as? Bool == false)
    #expect((webView as? NSView)?.frame.size == CGSize(width: 800, height: 600))
  }

  /// One diagram and one error drawn by the vendored Mermaid in a web view. Set `REXMD_DIAGRAM_PNG` to a path to keep
  /// the image for a look.
  @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "needs a window server"), .timeLimit(.minutes(1)))
  func theVendoredLibraryDrawsADiagramAndReportsAnError() async throws {
    let renderer = WebDiagramRenderer(library: vendoredMermaid)
    let theme = Theme.fallbackDark
    func render(_ source: String) async -> DiagramResult? {
      var outcome: DiagramResult?
      await OnceWaiter.wait { resume in
        renderer.render(source: source, colors: DiagramColors(theme), scale: 2) { result in
          outcome = result
          resume()
        }
      }
      return outcome
    }
    let drawn = await render("flowchart LR\n  A[Start] --> B{Choice}\n  B -- Yes --> C[Done]\n  B -- No --> A")
    guard case .image(let image, let size)? = drawn else {
      Issue.record("not drawn: \(String(describing: drawn))")
      return
    }
    #expect(size.width > 100 && size.height > 20)
    #expect(image.width == Int((size.width * 2).rounded()) && image.height == Int((size.height * 2).rounded()))
    if let path = ProcessInfo.processInfo.environment["REXMD_DIAGRAM_PNG"] {
      writePNG(image, on: theme.background, to: URL(fileURLWithPath: path))
    }
    let failed = await render("flowchart LR\n  A-->")
    guard case .failed(let message)? = failed else {
      Issue.record("not an error: \(String(describing: failed))")
      return
    }
    #expect(!MermaidDiagram.oneLine(message).isEmpty && renderer.isUsable)
    if let cause = WebDiagramRenderer.inMemoryCanvasCause {
      print("DiagramTests: the GPU canvas gave \(cause.debugDescription); diagrams were drawn on a canvas in memory")
    }
  }

  /// The canvas kept in memory, which diagrams are drawn on when WebKit cannot give the GPU canvas a buffer, draws the
  /// same diagram at the same size, with the same pixels covered give or take its edges.
  @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "needs a window server"), .timeLimit(.minutes(1)))
  func theCanvasKeptInMemoryDrawsTheSameDiagram() async throws {
    let source = "flowchart LR\n  A[Start] --> B{Choice}\n  B -- Yes --> C[Done]\n  B -- No --> A"
    var images: [CGImage] = []
    for drawsInMemory in [false, true] {
      let renderer = WebDiagramRenderer(library: vendoredMermaid, drawsInMemory: drawsInMemory)
      var outcome: DiagramResult?
      await OnceWaiter.wait { resume in
        renderer.render(source: source, colors: DiagramColors(.fallbackDark), scale: 2) { result in
          outcome = result
          resume()
        }
      }
      guard case .image(let image, _)? = outcome else {
        Issue.record("not drawn \(drawsInMemory ? "in memory" : "on the GPU canvas"): \(String(describing: outcome))")
        return
      }
      images.append(image)
    }
    let (gpu, memory) = (images[0], images[1])
    #expect(gpu.width == memory.width && gpu.height == memory.height)
    let covered = images.map { image in coveredPixels(image) }
    #expect(covered[1] > 0, "the diagram drawn in memory is empty")
    #expect(abs(covered[0] - covered[1]) <= covered[0] / 20, "pixels covered: \(covered[0]) and \(covered[1])")
  }
}

/// How many pixels of `image` are more than half opaque.
private func coveredPixels(_ image: CGImage) -> Int {
  let context = CGContext(
    data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
  return (0..<(image.width * image.height)).count(where: { bytes[$0 * 4 + 3] > 127 })
}

/// `image` over `background`, as the page draws it, written as a PNG.
private func writePNG(_ image: CGImage, on background: RGB, to url: URL) {
  let context = CGContext(
    data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setFillColor(background.cgColor)
  context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
  else { return }
  CGImageDestinationAddImage(destination, context.makeImage()!, nil)
  CGImageDestinationFinalize(destination)
}
