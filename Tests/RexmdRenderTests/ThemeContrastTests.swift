import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

/// The fallback themes are what tiles are drawn in until the terminal reports its colours.
@Suite struct ThemeContrastTests {
  static let fallbacks = [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)]

  /// Muted text (block quotes, list markers, front-matter keys) stays readable: at least the 4.5:1 WCAG AA ratio
  /// for body text against the background.
  @Test func mutedTextHasEnoughContrast() {
    for (name, theme) in Self.fallbacks {
      let ratio = contrastRatio(theme.muted, theme.background)
      #expect(ratio >= 4.5, "fallback \(name) muted \(theme.muted) has a contrast ratio of \(ratio)")
    }
  }

  /// Quote bars and table and front-matter borders stand out from the page.
  @Test func borderStandsOutFromTheBackground() {
    for (name, theme) in Self.fallbacks {
      let ratio = contrastRatio(theme.border, theme.background)
      #expect(ratio >= 1.6, "fallback \(name) border \(theme.border) has a contrast ratio of \(ratio)")
    }
  }

  /// A code box's fill sets it apart from the page without turning grey; its border carries the edge.
  @Test func codeBackgroundIsALightTint() {
    for (name, theme) in Self.fallbacks {
      let ratio = contrastRatio(theme.codeBackground, theme.background)
      #expect(
        (1.10...1.16).contains(ratio),
        "fallback \(name) code background \(theme.codeBackground) has a contrast ratio of \(ratio)")
    }
  }

  /// Inline code and keys, which have no outline in running text, stand out from the page on their fill alone.
  @Test func chipBackgroundStandsOutFromTheBackground() {
    for (name, theme) in Self.fallbacks {
      let ratio = contrastRatio(theme.chipBackground, theme.background)
      #expect(ratio >= 1.20, "fallback \(name) chip background \(theme.chipBackground) has a contrast ratio of \(ratio)")
    }
  }

  /// Every alert's title is readable on its tint: at least 4.5:1.
  @Test func alertTitlesHaveEnoughContrastOnTheirTint() {
    for (name, theme) in Self.fallbacks {
      for kind in [AlertKind.note, .tip, .important, .warning, .caution] {
        let title = theme.alertTitleColor(for: kind), tint = theme.alertTint(for: kind)
        let ratio = contrastRatio(title, tint)
        #expect(ratio >= 4.5, "fallback \(name) \(kind) title \(title) on \(tint) has a contrast ratio of \(ratio)")
      }
    }
  }
}

/// The WCAG 2 contrast ratio of two sRGB colours, from 1 to 21.
func contrastRatio(_ a: RGB, _ b: RGB) -> Double {
  let (lighter, darker) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
  return (lighter + 0.05) / (darker + 0.05)
}

/// The WCAG 2 relative luminance of an sRGB colour.
func luminance(_ color: RGB) -> Double {
  func linear(_ channel: UInt8) -> Double {
    let c = Double(channel) / 255
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
  }
  return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
}
