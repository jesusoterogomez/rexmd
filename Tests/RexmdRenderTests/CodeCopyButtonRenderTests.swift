import CoreGraphics
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal
import Testing

@Suite struct CodeCopyButtonRenderTests {
  static let themes = [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)]

  private func button(_ state: CodeCopyState, _ theme: Theme, scale: Double = 2) -> CGImage {
    ChromeRenderer.codeCopyButton(state: state, theme: theme, scale: scale)
  }

  private func distinctColours(_ image: CGImage) -> Set<[UInt8]> {
    let all = pixels(of: image)
    var colours: Set<[UInt8]> = []
    for index in stride(from: 0, to: all.bytes.count, by: 4) where all.bytes[index + 3] == 255 {
      colours.insert(Array(all.bytes[index..<index + 3]))
    }
    return colours
  }

  private func rgb(_ colour: RGB) -> [UInt8] { [colour.r, colour.g, colour.b] }

  @Test func theButtonIsARoundedSquareWithClearCorners() {
    for (name, theme) in Self.themes {
      let image = button(.normal, theme)
      #expect(image.width == 44 && image.height == 44, "\(name)")
      let all = pixels(of: image)
      #expect(all.bytes[3] == 0 && all.bytes[(44 * 44 - 1) * 4 + 3] == 0, "\(name): clear corners")
      // The top edge's middle is the border colour, opaque.
      let edge = (0 * 44 + 22) * 4
      #expect(Array(all.bytes[edge..<edge + 4]) == rgb(theme.border) + [255], "\(name): outline")
    }
  }

  @Test func theFillIsAShadeLighterThanTheCodeBlockOnADarkThemeAndLighterStillOnALightOne() {
    for (name, theme) in Self.themes {
      let image = button(.normal, theme)
      let inner = pixel(image, x: 6, y: 22)
      let code = theme.codeBackground
      let luma = { (c: RGB) in Double(c.r) + Double(c.g) + Double(c.b) }
      #expect(luma(inner) > luma(code), "\(name): lighter than the code block")
      #expect(inner != theme.background || !theme.isDark, "\(name)")
    }
  }

  @Test func theIconIsMutedAndBrighterWhenHovered() {
    for (name, theme) in Self.themes {
      let normal = distinctColours(button(.normal, theme)), hover = distinctColours(button(.hover, theme))
      #expect(normal.contains(rgb(theme.muted)), "\(name): the icon is muted")
      #expect(!hover.contains(rgb(theme.muted)), "\(name): a hovered icon is brighter")
      #expect(button(.normal, theme).width == button(.hover, theme).width, "\(name)")
    }
  }

  @Test func copiedGrowsLeftToHoldTheLabelAndShowsACheckInAccent() {
    for (name, theme) in Self.themes {
      let copied = button(.copied, theme)
      #expect(copied.width > button(.normal, theme).width && copied.height == 44, "\(name)")
      #expect(distinctColours(copied).contains(rgb(theme.accent)), "\(name): the check mark and label")
      #expect(!distinctColours(copied).contains(rgb(theme.muted)), "\(name): no copy icon")
      // The square at the right end is the button as before: the same corner pixels clear, its right edge intact.
      let all = pixels(of: copied)
      #expect(all.bytes[3] == 0 && all.bytes[(copied.width - 1) * 4 + 3] == 0, "\(name): clear corners")
    }
  }

  @Test func theSizeFollowsTheScale() {
    #expect(button(.normal, .fallbackDark, scale: 1).width == 22)
    #expect(button(.normal, .fallbackDark, scale: 3).height == 66)
  }
}
