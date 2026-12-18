import AppKit
import RexmdDocument
import RexmdTerminal

/// The colours a page is drawn in, taken from the terminal's theme.
public struct Theme: Equatable, Sendable {
  public var background, foreground, muted, accent, border: RGB
  /// The fill of code boxes and table headers, whose `border` outline carries their edge, so the fill stays light.
  public var codeBackground: RGB
  /// The fill of inline code and `<kbd>` keys, which have no outline of their own in running text to rely on.
  public var chipBackground: RGB
  /// The 16 ANSI colours: 0–7 normal, 8–15 bright. Index 4 is blue.
  public var palette: [RGB]
  public var isDark: Bool

  /// The fill behind `<mark>` text: the background moved a little toward the palette's yellow, so body text keeps its
  /// contrast on it.
  var markBackground: RGB { background.blended(toward: palette[3], by: isDark ? 0.25 : 0.3) }

  /// Derives the other colours from the terminal's foreground, background and palette.
  /// `palette` must hold 16 entries.
  public init(foreground: RGB, background: RGB, palette: [RGB]) {
    precondition(palette.count == 16, "a theme palette has 16 colours")
    self.foreground = foreground
    self.background = background
    self.palette = palette
    isDark = background.luma < 0.5
    // Less of the way on a light background, where the same blend leaves muted text near 3.5:1 against it. 32 % reaches
    // the 4.5:1 that body text needs for the fallback light theme; for a theme the terminal reports it is a target,
    // not a guarantee.
    muted = foreground.blended(toward: background, by: isDark ? 0.45 : 0.32)
    // A light background shows the same blend more faintly, so each goes further there. Against the background of the
    // fallback themes, code boxes reach about 1.12:1, chips over 1.2:1 and the border over 1.6:1.
    codeBackground = background.blended(toward: foreground, by: isDark ? 0.045 : 0.06)
    chipBackground = background.blended(toward: foreground, by: isDark ? 0.085 : 0.11)
    border = background.blended(toward: foreground, by: isDark ? 0.20 : 0.26)
    accent = palette[4]
  }

  /// Used until the terminal reports its colours.
  public static let fallbackDark = Theme(
    foreground: RGB(r: 220, g: 223, b: 228), background: RGB(r: 30, g: 32, b: 36),
    palette: [
      RGB(r: 40, g: 42, b: 46), RGB(r: 224, g: 108, b: 117), RGB(r: 152, g: 195, b: 121), RGB(r: 229, g: 192, b: 123),
      RGB(r: 97, g: 175, b: 239), RGB(r: 198, g: 120, b: 221), RGB(r: 86, g: 182, b: 194), RGB(r: 200, g: 204, b: 212),
      RGB(r: 92, g: 99, b: 112), RGB(r: 240, g: 128, b: 136), RGB(r: 170, g: 214, b: 140), RGB(r: 240, g: 206, b: 140),
      RGB(r: 125, g: 190, b: 245), RGB(r: 214, g: 146, b: 232), RGB(r: 110, g: 200, b: 212), RGB(r: 236, g: 239, b: 244),
    ])

  /// Used until the terminal reports its colours, when the terminal is known to be light.
  public static let fallbackLight = Theme(
    foreground: RGB(r: 36, g: 41, b: 47), background: RGB(r: 255, g: 255, b: 255),
    palette: [
      RGB(r: 56, g: 58, b: 66), RGB(r: 202, g: 18, b: 67), RGB(r: 56, g: 132, b: 56), RGB(r: 160, g: 106, b: 0),
      RGB(r: 34, g: 98, b: 220), RGB(r: 150, g: 36, b: 160), RGB(r: 0, g: 120, b: 150), RGB(r: 160, g: 161, b: 167),
      RGB(r: 105, g: 108, b: 119), RGB(r: 228, g: 86, b: 73), RGB(r: 80, g: 161, b: 79), RGB(r: 193, g: 132, b: 1),
      RGB(r: 64, g: 120, b: 242), RGB(r: 166, g: 38, b: 164), RGB(r: 1, g: 132, b: 188), RGB(r: 250, g: 250, b: 250),
    ])

  /// The colour of a GitHub alert's bar, title and tint.
  func color(for alert: AlertKind) -> RGB {
    switch alert {
    case .note: palette[4]
    case .tip: palette[2]
    case .important: palette[5]
    case .warning: palette[3]
    case .caution: palette[1]
    }
  }

  /// The fill behind a GitHub alert.
  func alertTint(for alert: AlertKind) -> RGB {
    background.blended(toward: color(for: alert), by: 0.1)
  }

  /// The colour of a GitHub alert's title: the alert's colour, moved toward the foreground in 5 % steps until it
  /// reaches 4.5:1 on the alert's tint. That darkens it on a light theme and lightens it on a dark one; the palette is
  /// unchanged.
  func alertTitleColor(for alert: AlertKind) -> RGB {
    let color = color(for: alert), tint = alertTint(for: alert)
    var title = color
    for step in 1...20 where title.contrastRatio(with: tint) < 4.5 {
      title = color.blended(toward: foreground, by: Double(step) / 20)
    }
    return title
  }

  /// The colour of a highlight.js scope such as `keyword` or `title.function`: that of the first dot-separated
  /// part that has one, so `title.function` takes `title`'s.
  func color(forScope scope: String) -> RGB {
    for part in scope.split(separator: ".") {
      switch part {
      case "keyword": return palette[5]
      case "string": return palette[2]
      case "comment": return muted
      case "number", "literal": return palette[3]
      case "title", "function": return palette[4]
      case "type", "built_in": return palette[6]
      default: continue
      }
    }
    return foreground
  }
}

extension RGB {
  /// Perceived brightness from 0 to 1: Rec. 709 weights on the gamma-encoded channels.
  var luma: Double {
    (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255
  }

  /// The WCAG 2 contrast ratio of this colour and `other`, from 1 to 21.
  func contrastRatio(with other: RGB) -> Double {
    let (a, b) = (relativeLuminance, other.relativeLuminance)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  /// The WCAG 2 relative luminance: Rec. 709 weights on the linear channels.
  private var relativeLuminance: Double {
    func linear(_ channel: UInt8) -> Double {
      let c = Double(channel) / 255
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
  }

  /// This colour moved `fraction` of the way toward `other`, channel by channel.
  func blended(toward other: RGB, by fraction: Double) -> RGB {
    func mix(_ a: UInt8, _ b: UInt8) -> UInt8 {
      UInt8((Double(a) + (Double(b) - Double(a)) * fraction).rounded())
    }
    return RGB(r: mix(r, other.r), g: mix(g, other.g), b: mix(b, other.b))
  }

  var cgColor: CGColor {
    CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
  }

  var nsColor: NSColor {
    NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
  }
}
