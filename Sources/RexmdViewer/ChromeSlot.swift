import RexmdLayout
import RexmdRender
import RexmdScroll

/// One chrome image held by the terminal: what it shows and the image id it lives under. A changed image is uploaded
/// under a new id and the old one deleted, so an id never stands for different pixels.
public struct ChromeSlot<Spec: Equatable> {
  public private(set) var spec: Spec?
  public private(set) var imageID: UInt32?

  public init() {}

  /// What to do so the terminal shows `wanted` (nil for nothing): `upload` is a new id to transmit `wanted` under,
  /// `delete` the image no longer shown. Both nil when the terminal already shows it.
  public mutating func show(_ wanted: Spec?, newID: () -> UInt32) -> (upload: UInt32?, delete: UInt32?) {
    if imageID != nil, wanted == spec { return (nil, nil) }
    let old = imageID
    spec = wanted
    imageID = wanted == nil ? nil : newID()
    return (imageID, old)
  }

  /// The terminal lost image `id`. When it is this slot's, the next `show` uploads again. Returns whether it was.
  public mutating func forget(imageID id: UInt32) -> Bool {
    guard id == imageID else { return false }
    imageID = nil
    spec = nil
    return true
  }
}

/// What the bar image shows. It is uploaded again only when one of these changes.
public struct BarSpec: Equatable, Sendable {
  public var widthPx, heightPx: Int
  public var path: String
  public var mode: ViewMode
  public var theme: Theme
  public var scale: Double
  /// What shows just left of the toggle (`Copied`, a zoom level, the `R` key cap); nil for nothing.
  public var note: BarNote?
  /// The part under the pointer, drawn as hovered; nil for none.
  public var hover: BarHover?

  public init(
    widthPx: Int, heightPx: Int, path: String, mode: ViewMode, theme: Theme, scale: Double, note: BarNote? = nil,
    hover: BarHover? = nil
  ) {
    self.widthPx = widthPx
    self.heightPx = heightPx
    self.path = path
    self.mode = mode
    self.theme = theme
    self.scale = scale
    self.note = note
    self.hover = hover
  }
}

/// What the find panel image shows. It is rendered again only when one of these changes: its text, the hovered button,
/// its size or place (`layout`), the scale or the theme.
public struct FindPanelSpec: Equatable, Sendable {
  public var layout: FindPanelLayout
  public var content: FindPanelContent
  /// The button under the pointer, drawn as hovered; nil for none.
  public var hover: FindPanelTarget?
  public var theme: Theme
  public var scale: Double

  public init(layout: FindPanelLayout, content: FindPanelContent, hover: FindPanelTarget?, theme: Theme, scale: Double) {
    self.layout = layout
    self.content = content
    self.hover = hover
    self.theme = theme
    self.scale = scale
  }
}

/// What the code block copy button image shows (or a diagram's expand button, by its `icon`). It is rendered again only
/// when its state, icon, the scale or the theme changes, not when it moves.
public struct CodeCopySpec: Equatable, Sendable {
  public var state: CodeCopyState
  public var icon: CodeCopyIcon
  public var theme: Theme
  public var scale: Double

  public init(state: CodeCopyState, icon: CodeCopyIcon = .copy, theme: Theme, scale: Double) {
    self.state = state
    self.icon = icon
    self.theme = theme
    self.scale = scale
  }
}

/// What the diagram viewer's zoom pill image shows: rendered again only when the zoom shown, the hovered button, its
/// place, the scale or the theme changes.
public struct DiagramControlsSpec: Equatable, Sendable {
  public var layout: DiagramViewerLayout
  public var zoomLabel: String
  public var hover: DiagramViewerTarget?
  public var theme: Theme
  public var scale: Double
}

/// What the diagram viewer's close button image shows.
public struct DiagramCloseSpec: Equatable, Sendable {
  public var layout: DiagramViewerLayout
  public var isHovered: Bool
  public var theme: Theme
  public var scale: Double
}

/// A chrome image of known pixel size.
protocol ImageSized {
  var widthPx: Int { get }
  var heightPx: Int { get }
}

/// What the backdrop image shows: the page's background colour, `widthPx` by `heightPx`, shown where overscroll pulls
/// the page's top down.
public struct BackdropSpec: Equatable, Sendable, ImageSized {
  public var widthPx, heightPx: Int
  public var theme: Theme

  public init(widthPx: Int, heightPx: Int, theme: Theme) {
    self.widthPx = widthPx
    self.heightPx = heightPx
    self.theme = theme
  }
}

/// What the link footer image shows: where the hovered link leads (`destination`, as `linkStatusText` gives it) and the
/// hint for a link that opens only with Cmd held, in a box at most `maxWidthPx` wide. It is uploaded again only when one
/// of these changes.
public struct FooterSpec: Equatable, Sendable {
  public var destination: String
  public var hint: String?
  /// Whether Cmd is held, so a click opens the link now: the hint then shows in the accent colour.
  public var hintActive: Bool
  public var maxWidthPx: Int
  public var theme: Theme
  public var scale: Double

  public init(
    destination: String, hint: String?, hintActive: Bool = false, maxWidthPx: Int, theme: Theme, scale: Double
  ) {
    self.destination = destination
    self.hint = hint
    self.hintActive = hintActive
    self.maxWidthPx = maxWidthPx
    self.theme = theme
    self.scale = scale
  }
}

/// The hint the link footer gives for a link that opens only with Cmd held.
public let linkCommandHint = "⌘-click to open"

/// The bar's note when a followed link is refused (a missing file, a file that could run something, a URL that is not
/// web or mail); the viewer log says why.
public let linkRefusedNote = "Not opened"

/// What the link footer says while the pointer is over the file path in the bar, and its hint.
public let pathFooterText = "Open in Finder"
public let pathCommandHint = "⌘-click"

/// What the progress strip image shows.
public struct ProgressSpec: Equatable, Sendable {
  public var widthPx, heightPx: Int
  public var theme: Theme

  public init(widthPx: Int, heightPx: Int, theme: Theme) {
    self.widthPx = widthPx
    self.heightPx = heightPx
    self.theme = theme
  }
}

/// What the scrollbar thumb image shows.
public struct ThumbSpec: Equatable, Sendable {
  public var lengthPx, opacityStep: Int
  public var theme: Theme
  public var scale: Double

  /// Nil, meaning no thumb, for a length or opacity step of 0.
  public init?(lengthPx: Int, opacityStep: Int, theme: Theme, scale: Double) {
    guard lengthPx > 0, opacityStep > 0 else { return nil }
    self.lengthPx = lengthPx
    self.opacityStep = opacityStep
    self.theme = theme
    self.scale = scale
  }
}

/// What a sliding diagram's sideways indicator image shows.
public struct SlideThumbSpec: Equatable, Sendable {
  public var widthPx, heightPx, opacityStep: Int
  public var theme: Theme

  /// Nil, meaning no indicator, for an empty size or an opacity step of 0.
  public init?(widthPx: Int, heightPx: Int, opacityStep: Int, theme: Theme) {
    guard widthPx > 0, heightPx > 0, opacityStep > 0 else { return nil }
    self.widthPx = widthPx
    self.heightPx = heightPx
    self.opacityStep = min(opacityStep, 3)
    self.theme = theme
  }
}
