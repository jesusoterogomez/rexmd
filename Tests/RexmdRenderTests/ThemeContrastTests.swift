import Foundation
import RexmdLayout
import RexmdTerminal
import Testing

/// The fallback themes are what tiles are drawn in until the terminal reports its colours.
@Suite struct ThemeContrastTests {
  /// Muted text (block quotes, list markers, front-matter keys) stays readable: at least the 4.5:1 WCAG AA ratio
  /// for body text against the background.
  @Test func mutedTextHasEnoughContrast() {
    for (name, theme) in [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)] {
      let ratio = contrastRatio(theme.muted, theme.background)
      #expect(ratio >= 4.5, "fallback \(name) muted \(theme.muted) has a contrast ratio of \(ratio)")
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
