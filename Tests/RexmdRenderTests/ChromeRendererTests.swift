import CoreGraphics
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal
import Testing

@Suite struct ChromeRendererTests {
  static let fallbacks = [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)]

  // MARK: the brief's tests

  @Test func barImageHasTheRightSizeAndActiveSegment() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    let img = ChromeRenderer.bar(layout: l, widthPx: 1200, path: "~/a.md", mode: .raw, theme: .fallbackDark, scale: 2)
    #expect(img.width == 1200 && img.height == 30)
    #expect(pixel(img, x: Int(l.rawSegment.minX) + 6, y: 15) == Theme.fallbackDark.border)
    #expect(pixel(img, x: Int(l.previewSegment.minX) + 6, y: 15) == Theme.fallbackDark.background)
  }

  // MARK: the bar

  /// The active segment is filled with `border` and labelled in `foreground`; the inactive one is unfilled and
  /// labelled in `muted`. Every pixel inside a segment, away from its rounded ends, lies between its fill and its
  /// label's colour, and each label leaves some ink.
  @Test func segmentsAreFilledAndLabelledByMode() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    for (name, theme) in Self.fallbacks {
      for mode in [ViewMode.raw, .preview] {
        let image = ChromeRenderer.bar(layout: l, widthPx: 1200, path: "~/a.md", mode: mode, theme: theme, scale: 2)
        let (active, inactive) = mode == .raw ? (l.rawSegment, l.previewSegment) : (l.previewSegment, l.rawSegment)
        let inkInActive = colors(in: active, of: image, inset: 8)
        let inkInInactive = colors(in: inactive, of: image, inset: 8)
        #expect(inkInActive.allSatisfy { lies($0, between: theme.border, and: theme.foreground) }, "\(name) \(mode)")
        #expect(inkInActive.contains { $0 != theme.border }, "\(name) \(mode): no active label")
        #expect(
          inkInInactive.allSatisfy { lies($0, between: theme.background, and: theme.muted) }, "\(name) \(mode)")
        #expect(inkInInactive.contains { $0 != theme.background }, "\(name) \(mode): no inactive label")
      }
    }
  }

  /// The path's ink stays between its left edge and its maximum width, however long the path, and the bottom 2 pt,
  /// where the progress strip goes, is left as background.
  @Test func pathStaysInItsSpaceAndTheStripRowsAreBackground() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    let long = "~/" + String(repeating: "a-very-long-folder-name/", count: 20) + "file.md"
    for (name, theme) in Self.fallbacks {
      let image = ChromeRenderer.bar(layout: l, widthPx: 1200, path: long, mode: .preview, theme: theme, scale: 2)
      let before = CGRect(x: 0, y: 0, width: l.pathLeftPx, height: 30)
      let gapStart = l.pathLeftPx + l.pathMaxWidthPx
      let gap = CGRect(x: gapStart, y: 0, width: Int(l.rawSegment.minX) - gapStart, height: 30)
      let strip = CGRect(x: 0, y: 30 - l.progressHeightPx, width: 1200, height: l.progressHeightPx)
      for (part, rect) in [("left margin", before), ("gap before the toggle", gap), ("strip rows", strip)] {
        #expect(colors(in: rect, of: image).allSatisfy { $0 == theme.background }, "\(name): ink in the \(part)")
      }
      let path = CGRect(x: l.pathLeftPx, y: 0, width: l.pathMaxWidthPx, height: 30)
      #expect(colors(in: path, of: image).contains { $0 != theme.background }, "\(name): no path")
    }
  }

  /// A pane narrower than the toggle still gives a bar of its width, with no room for the path.
  @Test func narrowPaneStillDrawsABar() {
    let l = ChromeLayout(paneWidthPx: 120, cellHeightPx: 30, scale: 2)
    let image = ChromeRenderer.bar(layout: l, widthPx: 120, path: "~/a.md", mode: .raw, theme: .fallbackDark, scale: 2)
    #expect(image.width == 120 && image.height == 30)
  }

  // MARK: the progress strip and the thumb

  @Test func progressStripIsSolidAccent() {
    for (name, theme) in Self.fallbacks {
      let strip = ChromeRenderer.progressStrip(widthPx: 300, heightPx: 4, theme: theme)
      #expect(strip.width == 300 && strip.height == 4)
      let all = CGRect(x: 0, y: 0, width: 300, height: 4)
      #expect(colors(in: all, of: strip).allSatisfy { $0 == theme.accent }, "\(name)")
    }
  }

  /// The thumb is 8 pt wide and fully rounded, `foreground` at 45 % opacity at step 3 and fainter by thirds below it;
  /// step 0 is the same size and wholly transparent.
  @Test func thumbOpacitySteps() {
    let theme = Theme.fallbackDark
    let alphas = (0...3).map { step in
      let thumb = ChromeRenderer.thumb(lengthPx: 100, scale: 2, theme: theme, opacityStep: step)
      #expect(thumb.width == 16 && thumb.height == 100)
      let bytes = pixels(of: thumb).bytes
      #expect(bytes[3] == 0, "step \(step): the top-left corner is not rounded")
      let middle = (50 * 16 + 8) * 4
      let alpha = Int(bytes[middle + 3])
      if alpha > 0 {
        // Premultiplied, so the colour is the foreground once divided by the alpha.
        let channels = (0..<3).map { Int((Double(bytes[middle + $0]) * 255 / Double(alpha)).rounded()) }
        let expected = [theme.foreground.r, theme.foreground.g, theme.foreground.b].map(Int.init)
        #expect(zip(channels, expected).allSatisfy { abs($0 - $1) <= 3 }, "step \(step): \(channels)")
      } else {
        #expect(bytes.allSatisfy { $0 == 0 }, "step \(step) is not wholly transparent")
      }
      return alpha
    }
    #expect(alphas[0] == 0)
    #expect(abs(alphas[1] - 38) <= 1 && abs(alphas[2] - 77) <= 1 && abs(alphas[3] - 115) <= 1, "\(alphas)")
  }
}

/// The colours of the pixels of `rect` in `image`, less `inset` pixels at its left and right ends.
private func colors(in rect: CGRect, of image: CGImage, inset: Int = 0) -> [RGB] {
  let all = pixels(of: image)
  var result: [RGB] = []
  for y in Int(rect.minY)..<Int(rect.maxY) {
    for x in (Int(rect.minX) + inset)..<(Int(rect.maxX) - inset) {
      let offset = (y * all.width + x) * 4
      result.append(RGB(r: all.bytes[offset], g: all.bytes[offset + 1], b: all.bytes[offset + 2]))
    }
  }
  return result
}

/// Whether each channel of `color` lies between those of `a` and `b`, give or take 1 for rounding.
private func lies(_ color: RGB, between a: RGB, and b: RGB) -> Bool {
  func within(_ c: UInt8, _ a: UInt8, _ b: UInt8) -> Bool {
    Int(c) >= Int(min(a, b)) - 1 && Int(c) <= Int(max(a, b)) + 1
  }
  return within(color.r, a.r, b.r) && within(color.g, a.g, b.g) && within(color.b, a.b, b.b)
}
