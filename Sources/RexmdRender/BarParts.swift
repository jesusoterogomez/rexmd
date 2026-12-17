import RexmdScroll

/// What the bar shows just left of the toggle.
public enum BarNote: Equatable, Sendable {
  /// `Copied`, or a zoom level, in the accent colour.
  case text(String)
  /// A key cap with this letter: the key that does what the pointer is over.
  case keyHint(String)
}

/// The bar part under the pointer, drawn as hovered.
public enum BarHover: Equatable, Sendable {
  /// A toggle segment: a faint fill.
  case segment(ViewMode)
  /// The path: accent and underlined, as a link that reveals the file in Finder.
  case path
}
