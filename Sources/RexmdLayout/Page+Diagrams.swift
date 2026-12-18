import AppKit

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
  /// Whether the page has built a drawn diagram and none of its diagrams is still waiting to be drawn.
  public var showsDrawnDiagrams: Bool {
    pendingDiagramCount == 0 && codeBoxes.contains { $0.diagram != nil }
  }

  /// Whether block `index` (as `codeBlock(atX:y:)` numbers them) is a drawn diagram.
  public func isDiagram(_ index: Int) -> Bool {
    codeBoxes.indices.contains(index) && codeBoxes[index].diagram != nil
  }

  /// Whether block `index` is a drawn diagram wider than its column, which scrolls sideways.
  public func isWideDiagram(_ index: Int) -> Bool {
    isDiagram(index) && codeScrollRange(of: codeBoxes[index]) > 0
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

/// A wide diagram as one picture, for sliding it sideways by moving an image instead of drawing the page's tiles again:
/// the diagram's bitmap as the page draws it, the page behind it, and where it sits.
public struct DiagramSlideSource: @unchecked Sendable {
  /// The diagram's bitmap, exactly the size the page draws it at, on transparency.
  public let picture: CGImage
  /// One pixel wide and as tall as `picture`: the page behind the diagram on each of its rows (the background, or the
  /// tint of a block around it), opaque.
  public let background: CGImage
  /// The picture's page rect with the diagram unscrolled: its left edge is the column's.
  public let frame: CGRect

  public var widthPx: Int { picture.width }
  public var heightPx: Int { picture.height }
}

extension Page {
  /// The most pixels a slide may have: the diagram viewer's largest picture.
  static let maximumSlidePixels = 16_000_000

  /// Diagram block `index` as a slide (`DiagramSlideSource`); nil for any other block, a diagram that fits its column,
  /// one not laid out or not decoded yet, and one larger than `maximumSlidePixels`. Composed with
  /// `ChromeRenderer.diagramSlide`, it shows across the block's box, from x `box.minX - frame.minX + offset`, exactly
  /// what the tiles show at that offset, but for the sideways indicator.
  public func diagramSlideSource(_ index: Int) -> DiagramSlideSource? {
    guard isDiagram(index), codeScrollRange(of: codeBoxes[index]) > 0,
      codeBoxes[index].characters.location < laidCharacters
    else { return nil }
    let location = codeBoxes[index].characters.location
    guard
      let cell = storage.attribute(.attachment, at: location, effectiveRange: nil)
        .flatMap({ ($0 as? NSTextAttachment)?.attachmentCell as? ImageAttachmentCell }),
      let picture = cell.readyBitmap, picture.width * picture.height <= Self.maximumSlidePixels,
      let frame = imageRect(at: location), Int(frame.width) == picture.width, Int(frame.height) == picture.height,
      let background = slideBackground(hiding: index, at: frame)
    else { return nil }
    return DiagramSlideSource(picture: picture, background: background, frame: frame)
  }

  /// The page behind code box `index` down `frame`'s rows, one pixel wide at its left edge, drawn without the box.
  private func slideBackground(hiding index: Int, at frame: CGRect) -> CGImage? {
    let height = Int(frame.height)
    guard height > 0,
      let context = CGContext(
        data: nil, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    hiddenCodeBox = index
    defer { hiddenCodeBox = nil }
    draw(rect: CGRect(x: frame.minX, y: frame.minY, width: 1, height: frame.height), in: context)
    return context.makeImage()
  }
}
