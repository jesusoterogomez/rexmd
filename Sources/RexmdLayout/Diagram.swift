import CoreGraphics
import RexmdDocument

/// Mermaid diagrams: which code blocks are diagrams, and what a diagram is rendered from.
public enum MermaidDiagram {
  /// Whether a fenced code block whose info string starts with `language` is a Mermaid diagram: `mermaid` in any case.
  /// The parser keeps only the info string's first word, so `mermaid title="x"` counts too.
  public static func isDiagram(language: String?) -> Bool {
    language?.lowercased() == "mermaid"
  }

  /// Whether any of `blocks`, or any block inside them, is a Mermaid diagram.
  public static func containsDiagram(_ blocks: [Block]) -> Bool {
    blocks.contains { block in
      switch block.kind {
      case .codeBlock(let language, _): isDiagram(language: language)
      case .blockQuote(let children), .alert(_, let children), .footnoteDefinition(_, let children):
        containsDiagram(children)
      case .list(_, _, let items): items.contains { containsDiagram($0.blocks) }
      case .heading, .paragraph, .table, .thematicBreak, .frontMatter, .html: false
      }
    }
  }

  /// The line shown under a diagram's code when the diagram is not drawn.
  static func note(for result: DiagramResult) -> String? {
    switch result {
    case .image: nil
    case .failed(let message): "Mermaid diagram: " + oneLine(message)
    case .unavailable: "Mermaid diagram: renderer not installed"
    }
  }

  /// `message` on one line: its first line that is not blank, trimmed, and at most `maximumMessageLength` characters,
  /// ending in an ellipsis when cut. Mermaid's parse errors go on to draw the source line and a caret under it.
  static func oneLine(_ message: String) -> String {
    let line =
      message.split(whereSeparator: \.isNewline).lazy
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty } ?? ""
    guard !line.isEmpty else { return "could not be drawn" }
    guard line.count > maximumMessageLength else { return line }
    return line.prefix(maximumMessageLength - 1).trimmingCharacters(in: .whitespaces) + "…"
  }

  /// The longest error message shown, in characters.
  static let maximumMessageLength = 160
}

/// The theme colours a diagram is drawn in, as `0xRRGGBB` values.
struct DiagramColors: Hashable, Sendable {
  var background, foreground, muted, accent, surface, border: UInt32
  var isDark: Bool

  init(_ theme: Theme) {
    background = theme.background.packed
    foreground = theme.foreground.packed
    muted = theme.muted.packed
    accent = theme.accent.packed
    surface = theme.codeBackground.packed
    border = theme.border.packed
    isDark = theme.isDark
  }

  /// `value` as CSS, `#rrggbb`.
  static func css(_ value: UInt32) -> String {
    let hex = String(value, radix: 16)
    return "#" + String(repeating: "0", count: max(0, 6 - hex.count)) + hex
  }
}

/// What a rendered diagram depends on: its source, the colours and the device pixels per point it is drawn at.
struct DiagramKey: Hashable, Sendable {
  var source: String
  var colors: DiagramColors
  var scale: CGFloat
}

/// A diagram as rendered.
enum DiagramResult: @unchecked Sendable {
  /// The diagram drawn at its key's scale, and its natural size in points.
  case image(CGImage, size: CGSize)
  /// Mermaid could not draw it; its message, which may run over several lines.
  case failed(String)
  /// The Mermaid library is not installed.
  case unavailable

  /// The bytes the result holds.
  var byteCount: Int {
    if case .image(let image, _) = self { return image.bytesPerRow * image.height }
    return 0
  }
}
