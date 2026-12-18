import CoreGraphics

/// A drawn Mermaid diagram as the page shows it, for the diagram viewer.
public struct DiagramPicture: @unchecked Sendable {
  /// The diagram's Mermaid source.
  public let source: String
  /// Its number among the document's Mermaid blocks, in document order (`MermaidDiagram.sources`).
  public let ordinal: Int
  /// Its natural size in points.
  public let naturalSize: CGSize
  /// The page's device pixels per point (display scale times zoom), at which `image` was drawn.
  public let scale: CGFloat
  /// The bitmap, on transparency.
  public let image: CGImage
}

/// Drawn Mermaid diagrams on the page: which block is one, and what the diagram viewer shows of it.
extension Page {
  /// Whether block `index` (as `codeBlock(atX:y:)` numbers them) is a drawn diagram.
  public func isDiagram(_ index: Int) -> Bool {
    codeBoxes.indices.contains(index) && codeBoxes[index].diagram != nil
  }

  /// The drawn diagram under page position (`x`, `y`), by its block number; nil elsewhere. Never lays out.
  public func diagramBlock(atX x: Double, y: Double) -> Int? {
    codeBlock(atX: x, y: y).flatMap { isDiagram($0) ? $0 : nil }
  }

  /// Diagram block `index` as drawn for this page; nil for another block, or when its bitmap is no longer kept.
  public func diagramPicture(_ index: Int) -> DiagramPicture? {
    guard isDiagram(index), let diagram = codeBoxes[index].diagram,
      case .image(let image, _) = diagrams?.result(for: diagram.key)
    else { return nil }
    return DiagramPicture(
      source: diagram.key.source, ordinal: diagram.ordinal, naturalSize: diagram.naturalSize, scale: diagram.key.scale,
      image: image)
  }
}
