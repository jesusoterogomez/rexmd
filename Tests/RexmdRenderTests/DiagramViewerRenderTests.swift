import CoreGraphics
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal
import Testing

@Suite struct DiagramViewerRenderTests {
  static let themes = [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)]
  let layout = DiagramViewerLayout(paneWidthPx: 1_600, paneHeightPx: 1_080, viewTopPx: 60, scale: 2)!

  @Test func theExpandButtonLooksLikeTheCopyButtonWithAnotherIcon() {
    for (name, theme) in Self.themes {
      let copy = pixels(of: ChromeRenderer.codeCopyButton(state: .normal, theme: theme, scale: 2))
      let expand = pixels(of: ChromeRenderer.codeCopyButton(state: .normal, icon: .expand, theme: theme, scale: 2))
      #expect(expand.width == copy.width && expand.height == copy.height, "\(name)")
      // The same box: its edge and its corners.
      #expect(Array(expand.bytes[0..<4]) == Array(copy.bytes[0..<4]), "\(name)")
      let edge = 22 * 4
      #expect(Array(expand.bytes[edge..<edge + 4]) == Array(copy.bytes[edge..<edge + 4]), "\(name)")
      #expect(expand.bytes != copy.bytes, "\(name): another icon")
    }
  }

  @Test func thePillAndTheCloseButtonAreRoundedBoxesOfTheirLayoutsSize() {
    for (name, theme) in Self.themes {
      let pill = ChromeRenderer.diagramControls(layout: layout, zoomLabel: "100 %", hover: nil, theme: theme, scale: 2)
      #expect(pill.width == Int(layout.pill.width) && pill.height == Int(layout.pill.height), "\(name)")
      let close = ChromeRenderer.diagramCloseButton(layout: layout, isHovered: false, theme: theme, scale: 2)
      #expect(close.width == 64 && close.height == 64, "\(name)")
      let all = pixels(of: pill)
      #expect(all.bytes[3] == 0, "\(name): clear corner")
      #expect(pixel(pill, x: Int(layout.pill.width) / 2, y: 0) == theme.border, "\(name): outline")
    }
  }

  @Test func aHoveredButtonAndAnotherZoomChangeThePill() {
    let theme = Theme.fallbackDark
    let plain = pixels(of: ChromeRenderer.diagramControls(layout: layout, zoomLabel: "100 %", hover: nil, theme: theme, scale: 2))
    let hovered = pixels(
      of: ChromeRenderer.diagramControls(layout: layout, zoomLabel: "100 %", hover: .zoomIn, theme: theme, scale: 2))
    let zoomed = pixels(of: ChromeRenderer.diagramControls(layout: layout, zoomLabel: "150 %", hover: nil, theme: theme, scale: 2))
    #expect(plain.bytes != hovered.bytes && plain.bytes != zoomed.bytes)
  }

  @Test func thePictureIsTheDiagramOnThePageBackgroundTopRowFirst() {
    // A 4 x 2 diagram, transparent on top and red below.
    let context = CGContext(
      data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 1))
    let diagram = context.makeImage()!
    var memory = [UInt8](repeating: 0, count: 4 * 2 * 4)
    let background = RGB(r: 10, g: 20, b: 30)
    memory.withUnsafeMutableBytes {
      ChromeRenderer.diagramPicture(diagram, widthPx: 4, heightPx: 2, background: background, into: $0.baseAddress!)
    }
    #expect(Array(memory[0..<4]) == [10, 20, 30, 255])
    #expect(Array(memory[16..<20]) == [255, 0, 0, 255])
  }
}
