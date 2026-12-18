import AppKit
import CoreGraphics
import CoreText
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal
import Testing

@Suite struct ChromeRendererTests {
  static let fallbacks = [("dark", Theme.fallbackDark), ("light", Theme.fallbackLight)]
  /// The scales and cell heights bars are drawn at: a pane 600 pt wide.
  static let sizes = [(scale: 1.0, cellHeightPx: 15, widthPx: 600), (scale: 2.0, cellHeightPx: 30, widthPx: 1200)]

  // MARK: the brief's tests

  /// The brief expected `border` in the active segment; the active fill is now `chipBackground` (a later ruling).
  @Test func barImageHasTheRightSizeAndActiveSegment() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    let img = ChromeRenderer.bar(layout: l, widthPx: 1200, path: "~/a.md", mode: .raw, theme: .fallbackDark, scale: 2)
    #expect(img.width == 1200 && img.height == l.barHeightPx && l.barHeightPx == 76)
    let middle = Int(l.rawSegment.midY)
    #expect(pixel(img, x: Int(l.rawSegment.minX) + 6, y: middle) == Theme.fallbackDark.chipBackground)
    #expect(pixel(img, x: Int(l.previewSegment.minX) + 6, y: middle) == Theme.fallbackDark.background)
    // The bar's padding: background above and below the toggle.
    for y in [Int(l.rawSegment.minY) - 1, Int(l.rawSegment.maxY)] {
      #expect(pixel(img, x: Int(l.rawSegment.midX), y: y) == Theme.fallbackDark.background, "y \(y)")
    }
  }

  // MARK: the bar

  /// The active segment is filled with `chipBackground` and labelled in `foreground`; the inactive one is unfilled and
  /// labelled in `muted`. Every pixel inside a segment, away from its rounded ends and the outline, lies between its
  /// fill and its label's colour, and each label leaves some ink. A 1 px `border` outline runs around both segments.
  @Test func segmentsAreFilledLabelledAndOutlined() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    for (name, theme) in Self.fallbacks {
      for mode in [ViewMode.raw, .preview] {
        let image = ChromeRenderer.bar(layout: l, widthPx: 1200, path: "~/a.md", mode: mode, theme: theme, scale: 2)
        let (active, inactive) = mode == .raw ? (l.rawSegment, l.previewSegment) : (l.previewSegment, l.rawSegment)
        let inkInActive = colors(in: active.insetBy(dx: 8, dy: 1), of: image)
        let inkInInactive = colors(in: inactive.insetBy(dx: 8, dy: 1), of: image)
        #expect(
          inkInActive.allSatisfy { lies($0, between: theme.chipBackground, and: theme.foreground) }, "\(name) \(mode)")
        #expect(inkInActive.contains { $0 != theme.chipBackground }, "\(name) \(mode): no active label")
        #expect(
          inkInInactive.allSatisfy { lies($0, between: theme.background, and: theme.muted) }, "\(name) \(mode)")
        #expect(inkInInactive.contains { $0 != theme.background }, "\(name) \(mode): no inactive label")
        let (top, bottom) = (Int(l.rawSegment.minY), Int(l.rawSegment.maxY) - 1)
        for x in [Int(l.rawSegment.midX), Int(l.previewSegment.midX)] {
          #expect(pixel(image, x: x, y: top) == theme.border, "\(name) \(mode): no outline at the top, x \(x)")
          #expect(pixel(image, x: x, y: bottom) == theme.border, "\(name) \(mode): no outline at the bottom, x \(x)")
        }
        let middle = Int(l.rawSegment.midY)
        #expect(pixel(image, x: Int(l.rawSegment.minX), y: middle) == theme.border, "\(name) \(mode): left outline")
        #expect(
          pixel(image, x: Int(l.previewSegment.maxX) - 1, y: middle) == theme.border, "\(name) \(mode): right outline")
      }
    }
  }

  /// The path is drawn in `muted` and its ink stays between its left edge and its maximum width, however long the
  /// path. The bottom 2 pt is `border` across the whole bar: the bar's edge, which no path ink reaches.
  @Test func pathStaysInItsSpaceAboveTheEdge() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    let long = "~/" + String(repeating: "a-very-long-folder-name/", count: 20) + "file.mdgjpqy"
    for (name, theme) in Self.fallbacks {
      let image = ChromeRenderer.bar(layout: l, widthPx: 1200, path: long, mode: .preview, theme: theme, scale: 2)
      let rowsAbove = l.barHeightPx - l.progressHeightPx
      let before = CGRect(x: 0, y: 0, width: l.pathLeftPx, height: rowsAbove)
      let gapStart = l.pathLeftPx + l.pathMaxWidthPx
      let gap = CGRect(x: gapStart, y: 0, width: Int(l.rawSegment.minX) - gapStart, height: rowsAbove)
      for (part, rect) in [("left margin", before), ("gap before the toggle", gap)] {
        #expect(colors(in: rect, of: image).allSatisfy { $0 == theme.background }, "\(name): ink in the \(part)")
      }
      let edge = CGRect(x: 0, y: rowsAbove, width: 1200, height: l.progressHeightPx)
      #expect(colors(in: edge, of: image).allSatisfy { $0 == theme.border }, "\(name): the edge is not border")
      let path = colors(in: CGRect(x: l.pathLeftPx, y: 0, width: l.pathMaxWidthPx, height: rowsAbove), of: image)
      #expect(path.contains { $0 != theme.background }, "\(name): no path")
      #expect(path.allSatisfy { lies($0, between: theme.background, and: theme.muted) }, "\(name): path not muted")
    }
  }

  /// A faint note (the key block's "Run rexmd setup") is drawn in `muted`, where `Copied` would be `accent`: with no
  /// path, every pixel left of the toggle lies between `background` and `muted`, and there is ink.
  @Test func aFaintNoteIsMuted() {
    let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
    for (name, theme) in Self.fallbacks {
      let image = ChromeRenderer.bar(
        layout: l, widthPx: 1200, path: "", mode: .preview, theme: theme, scale: 2,
        note: .faint("Run rexmd setup to update Rex keys"))
      let left = colors(
        in: CGRect(x: 0, y: 0, width: Int(l.rawSegment.minX), height: l.barHeightPx - l.progressHeightPx), of: image)
      #expect(left.contains { $0 != theme.background }, "\(name): no note")
      #expect(left.allSatisfy { lies($0, between: theme.background, and: theme.muted) }, "\(name): note not muted")
    }
  }

  /// Descenders of the path are whole: below the baseline the path's ink reaches as far as the same text drawn
  /// unclipped in a tall bitmap, at scales 1 and 2.
  @Test func pathDescendersAreWhole() {
    let text = "ÅÉgjpqy", reference = "ÅÉH"
    for (scale, cellHeightPx, widthPx) in Self.sizes {
      let l = ChromeLayout(paneWidthPx: widthPx, cellHeightPx: cellHeightPx, scale: scale)
      let theme = Theme.fallbackDark
      func lowest(_ path: String) -> Int {
        let image = ChromeRenderer.bar(layout: l, widthPx: widthPx, path: path, mode: .raw, theme: theme, scale: scale)
        let rect = CGRect(x: l.pathLeftPx, y: 0, width: l.pathMaxWidthPx, height: l.barHeightPx - l.progressHeightPx)
        return lowestInkRow(in: rect, of: image, background: theme.background)
      }
      let font = NSFont.systemFont(ofSize: 13 * scale, weight: .medium)
      let expected = unclippedLowestInkRow(text, font: font) - unclippedLowestInkRow(reference, font: font)
      #expect(lowest(text) - lowest(reference) == expected, "scale \(scale)")
    }
  }

  /// The descender of `preview` is whole and inside its segment's outline: measured above the outline's bottom row, the
  /// label reaches as far below the baseline as `preview` drawn unclipped, at scales 1 and 2. A descender reaching
  /// into the outline row, or one cut short, would measure shorter.
  @Test func labelDescendersAreWhole() {
    for (scale, cellHeightPx, widthPx) in Self.sizes {
      let l = ChromeLayout(paneWidthPx: widthPx, cellHeightPx: cellHeightPx, scale: scale)
      let theme = Theme.fallbackDark
      // Each label measured in its inactive segment, which has the bar's background.
      func lowest(_ segment: CGRect, mode: ViewMode) -> Int {
        let image = ChromeRenderer.bar(layout: l, widthPx: widthPx, path: "", mode: mode, theme: theme, scale: scale)
        // Clear of the 6 pt rounded corners, whose curve would otherwise count as ink in the bottom rows.
        return lowestInkRow(in: segment.insetBy(dx: 8 * scale, dy: 1), of: image, background: theme.background)
      }
      let preview = lowest(l.previewSegment, mode: .raw), raw = lowest(l.rawSegment, mode: .preview)
      // Inactive labels are 13 pt regular.
      let font = NSFont.systemFont(ofSize: 13 * scale, weight: .regular)
      let expected = unclippedLowestInkRow("preview", font: font) - unclippedLowestInkRow("raw", font: font)
      #expect(preview - raw == expected, "scale \(scale)")
    }
  }

  /// Panes of 60 pt and 160 pt: no path, the control between 10 pt margins, and a label only where it fits whole
  /// (none at 60 pt, both at 160 pt).
  @Test func narrowPanes() {
    let theme = Theme.fallbackDark
    for (widthPt, labelled) in [(60, false), (160, true)] {
      let widthPx = widthPt * 2
      let l = ChromeLayout(paneWidthPx: widthPx, cellHeightPx: 30, scale: 2)
      let image = ChromeRenderer.bar(
        layout: l, widthPx: widthPx, path: "~/a.md", mode: .raw, theme: theme, scale: 2)
      #expect(image.width == widthPx && image.height == l.barHeightPx)
      let left = colors(
        in: CGRect(x: 0, y: 0, width: Int(l.rawSegment.minX), height: l.barHeightPx - l.progressHeightPx), of: image)
      #expect(left.allSatisfy { $0 == theme.background }, "\(widthPt) pt: ink left of the control")
      #expect(pixel(image, x: 20, y: Int(l.rawSegment.midY)) == theme.border, "\(widthPt) pt: no left outline")
      // Clear of the 12 px rounded corners.
      let active = colors(in: l.rawSegment.insetBy(dx: 12, dy: 1), of: image)
      let inactive = colors(in: l.previewSegment.insetBy(dx: 12, dy: 1), of: image)
      #expect(active.contains { $0 != theme.chipBackground } == labelled, "\(widthPt) pt: raw label")
      #expect(inactive.contains { $0 != theme.background } == labelled, "\(widthPt) pt: preview label")
    }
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
      if alpha == 0 { #expect(bytes.allSatisfy { $0 == 0 }, "step \(step) is not wholly transparent") }
      return alpha
    }
    #expect(alphas[0] == 0)
    #expect(abs(alphas[1] - 38) <= 1 && abs(alphas[2] - 77) <= 1 && abs(alphas[3] - 115) <= 1, "\(alphas)")
  }

  /// A sliding diagram's sideways indicator, as its own image: the size it is asked for, fully rounded, and the page's
  /// indicator colour (`foreground` at 45 % when solid, fainter by thirds).
  @Test func theSidewaysThumbIsARoundedBarOfItsSizeInTheIndicatorsColour() {
    let theme = Theme.fallbackDark
    let alphas = (1...3).map { step in
      let thumb = ChromeRenderer.sidewaysThumb(widthPx: 120, heightPx: 6, theme: theme, opacityStep: step)
      #expect(thumb.width == 120 && thumb.height == 6)
      let bytes = pixels(of: thumb).bytes
      let middle = Int(bytes[(3 * 120 + 60) * 4 + 3])
      #expect(Int(bytes[3]) * 3 < middle, "step \(step): the top-left corner is not rounded")
      return middle
    }
    #expect(abs(alphas[0] - 38) <= 1 && abs(alphas[1] - 77) <= 1 && abs(alphas[2] - 115) <= 1, "\(alphas)")
  }

  // MARK: the find panel

  private func panel(
    _ content: FindPanelContent, hover: FindPanelTarget? = nil, theme: Theme, paneWidthPx: Int = 1200
  ) -> (FindPanelLayout, CGImage) {
    let layout = FindPanelLayout(paneWidthPx: paneWidthPx, barHeightPx: 76, rightLimitPx: paneWidthPx - 26, scale: 2)!
    return (layout, ChromeRenderer.findPanel(layout: layout, content: content, hover: hover, theme: theme, scale: 2))
  }

  /// A rect in panel-image coordinates for one in pane coordinates.
  private func local(_ rect: CGRect, in layout: FindPanelLayout) -> CGRect {
    rect.offsetBy(dx: -layout.box.minX, dy: -layout.box.minY)
  }

  /// The pixels that differ between two bar images, as a bounding box; nil when they are alike.
  private func changed(_ a: CGImage, _ b: CGImage) -> CGRect? {
    let (p, q) = (pixels(of: a), pixels(of: b))
    var box: CGRect?
    for y in 0..<p.height {
      for x in 0..<p.width where p.bytes[(y * p.width + x) * 4..<(y * p.width + x) * 4 + 4] != q.bytes[(y * p.width + x) * 4..<(y * p.width + x) * 4 + 4] {
        let point = CGRect(x: x, y: y, width: 1, height: 1)
        box = box.map { $0.union(point) } ?? point
      }
    }
    return box
  }

  /// The bar shows only the path and the toggle, whatever find is doing: it takes no find parameter, and the whole path's
  /// room is the path's.
  @Test func theBarHasNoFindField() {
    let theme = Theme.fallbackDark
    let l = ChromeLayout(paneWidthPx: 600, cellHeightPx: 15, scale: 1)
    let path = "~/projects/some/deeply/nested/folder/structure/with-a-long-document-name.md"
    let image = ChromeRenderer.bar(layout: l, widthPx: 600, path: path, mode: .preview, theme: theme, scale: 1)
    #expect(image.width == 600 && image.height == l.barHeightPx)
    // The bar's centre between the path's room and the toggle holds no panel: only the background (and the path's text).
    let extent = ChromeRenderer.pathExtent(layout: l, path: path, scale: 1, note: nil)
    #expect(extent.map { $0.upperBound <= l.pathLeftPx + l.pathMaxWidthPx } == true)
  }

  /// The panel is an image of the panel's size on transparency: a rounded box in the bar's background with a `border`
  /// outline, clear corners, a divider, and the query and count; in the dark and the light theme.
  @Test func thePanelIsARoundedBoxWithAnOutline() {
    for (name, theme) in Self.fallbacks {
      let (layout, image) = panel(FindPanelContent(query: "needle", count: "3/17"), theme: theme)
      #expect(image.width == Int(layout.box.width) && image.height == Int(layout.box.height), "\(name)")
      let all = pixels(of: image)
      func at(_ x: Int, _ y: Int) -> [UInt8] { Array(all.bytes[(y * all.width + x) * 4..<(y * all.width + x) * 4 + 4]) }
      #expect(at(0, 0)[3] == 0 && at(all.width - 1, all.height - 1)[3] == 0, "\(name): clear corners")
      // The top edge's middle is the border, just inside it the background, and the outline is opaque.
      #expect(at(all.width / 2, 0)[3] == 255, "\(name)")
      let edge = at(all.width / 2, 0)
      #expect(RGB(r: edge[0], g: edge[1], b: edge[2]) == theme.border, "\(name): outline")
      let inner = at(all.width / 2, 4)
      #expect(RGB(r: inner[0], g: inner[1], b: inner[2]) == theme.background, "\(name): background")
      // The divider sits left of the buttons, in the border colour.
      let dividerX = Int(layout.dividerX - layout.box.minX)
      let middle = at(dividerX, all.height / 2)
      #expect(RGB(r: middle[0], g: middle[1], b: middle[2]) == theme.border, "\(name): divider")
    }
  }

  /// The query is `foreground`, the caret `accent`, the count `muted`'s direction at the text's right end.
  @Test func thePanelShowsTheQueryAccentCaretAndCount() {
    for (name, theme) in Self.fallbacks {
      let (layout, withCount) = panel(FindPanelContent(query: "needle", count: "3/17"), theme: theme)
      let (_, noCount) = panel(FindPanelContent(query: "needle", count: ""), theme: theme)
      let text = local(CGRect(x: layout.textLeftPx, y: layout.box.minY, width: layout.textRightPx - layout.textLeftPx, height: layout.box.height), in: layout)
      let inside = colors(in: text, of: withCount)
      #expect(inside.contains(theme.foreground), "\(name): query")
      #expect(inside.contains(theme.accent), "\(name): caret")
      let countChange = changed(noCount, withCount)
      #expect(countChange.map { $0.minX > text.midX && $0.maxX <= text.maxX } == true, "\(name): count at the right of the text")
      #expect(colors(in: countChange ?? .zero, of: withCount).contains { lies($0, between: theme.background, and: theme.muted) })
    }
  }

  /// An empty query shows the hint and a caret; a selected one a wash and no caret; a long query keeps its end in view.
  @Test func thePanelShowsHintSelectionAndTheEndOfALongQuery() {
    for (name, theme) in Self.fallbacks {
      let (layout, empty) = panel(FindPanelContent(query: "", count: ""), theme: theme)
      let (_, typed) = panel(FindPanelContent(query: "x", count: ""), theme: theme)
      let (_, selected) = panel(FindPanelContent(query: "x", count: "", isSelected: true), theme: theme)
      let text = local(CGRect(x: layout.textLeftPx, y: layout.box.minY, width: layout.textRightPx - layout.textLeftPx, height: layout.box.height), in: layout)
      #expect(colors(in: text, of: empty).contains(theme.accent), "\(name): caret in an empty field")
      #expect(changed(empty, typed) != nil, "\(name): hint")
      func caretColumn(_ image: CGImage) -> Int? {
        (Int(text.minX)..<Int(text.maxX)).last { x in
          colors(in: CGRect(x: x, y: Int(text.minY), width: 1, height: Int(text.height)), of: image).contains(theme.accent)
        }
      }
      #expect(caretColumn(selected) == nil, "\(name): a selected query has no caret")
      #expect(caretColumn(typed) != nil, "\(name): a typed query has one")
      #expect(changed(typed, selected) != nil, "\(name): wash")
      // A query far wider than the panel is drawn from its end: the caret stays inside the text's room.
      let long = String(repeating: "abcdefghij", count: 20) + "END"
      let (_, wide) = panel(FindPanelContent(query: long, count: "0/0"), theme: theme)
      #expect(caretColumn(wide) != nil, "\(name): the caret of a long query")
    }
  }

  /// A hovered button has a brighter icon and a faint fill; the other buttons and the text do not change.
  @Test func aHoveredButtonIsBrighterWithAFaintFill() {
    for (name, theme) in Self.fallbacks {
      let content = FindPanelContent(query: "needle", count: "3/17")
      let (layout, plain) = panel(content, theme: theme)
      for (target, button) in [
        (FindPanelTarget.previous, layout.previousButton), (.next, layout.nextButton), (.close, layout.closeButton),
      ] {
        let (_, hovered) = panel(content, hover: target, theme: theme)
        let box = local(button, in: layout)
        let diff = changed(plain, hovered)
        #expect(diff.map { box.insetBy(dx: -1, dy: -1).contains($0) } == true, "\(name) \(target): \(String(describing: diff))")
        // The fill is a faint shift from the background: some pixel of the button is neither background nor the icon's muted.
        let inside = colors(in: box.insetBy(dx: 2, dy: 2), of: hovered)
        #expect(inside.contains { $0 != theme.background && lies($0, between: theme.background, and: theme.foreground) }, "\(name) \(target)")
      }
    }
  }

  /// Every button has an icon in `muted`, drawn at its centre, not at its edge.
  @Test func eachButtonDrawsItsIconInMuted() {
    for (name, theme) in Self.fallbacks {
      let (layout, image) = panel(FindPanelContent(query: "", count: ""), theme: theme)
      for button in [layout.previousButton, layout.nextButton, layout.closeButton] {
        let box = local(button, in: layout)
        let centre = box.insetBy(dx: box.width / 2 - 14, dy: box.height / 2 - 10)
        #expect(colors(in: centre, of: image).contains { $0 != theme.background }, "\(name): icon")
        let edges = CGRect(x: box.minX, y: box.minY + 2, width: 6, height: box.height - 4)
        #expect(colors(in: edges, of: image).allSatisfy { $0 == theme.background }, "\(name): button's edge is empty")
      }
    }
  }

  // MARK: bytes for the terminal

  /// The thumb's transmitted bytes have straight alpha: an interior pixel is the theme's `foreground` at the step's
  /// opacity. An opaque image's bytes are its pixels unchanged.
  @Test func straightRGBA() {
    for (name, theme) in Self.fallbacks {
      for (step, expectedAlpha) in [(1, 38), (2, 77), (3, 115)] {
        let thumb = ChromeRenderer.thumb(lengthPx: 100, scale: 2, theme: theme, opacityStep: step)
        let bytes = ChromeRenderer.straightRGBA(thumb)
        #expect(bytes.count == 16 * 100 * 4)
        let middle = (50 * 16 + 8) * 4
        let expected = [theme.foreground.r, theme.foreground.g, theme.foreground.b]
        let channels = zip(bytes[middle..<middle + 3], expected).allSatisfy { abs(Int($0) - Int($1)) <= 3 }
        #expect(channels, "\(name) step \(step): \(Array(bytes[middle..<middle + 4]))")
        #expect(abs(Int(bytes[middle + 3]) - expectedAlpha) <= 1, "\(name) step \(step)")
      }
      let l = ChromeLayout(paneWidthPx: 1200, cellHeightPx: 30, scale: 2)
      let bar = ChromeRenderer.bar(layout: l, widthPx: 1200, path: "~/a.md", mode: .raw, theme: theme, scale: 2)
      #expect(ChromeRenderer.straightRGBA(bar) == pixels(of: bar).bytes, "\(name)")
    }
  }
}

/// The colours of the pixels of `rect` in `image`.
private func colors(in rect: CGRect, of image: CGImage) -> [RGB] {
  let all = pixels(of: image)
  var result: [RGB] = []
  for y in Int(rect.minY)..<Int(rect.maxY) {
    for x in Int(rect.minX)..<Int(rect.maxX) {
      let offset = (y * all.width + x) * 4
      result.append(RGB(r: all.bytes[offset], g: all.bytes[offset + 1], b: all.bytes[offset + 2]))
    }
  }
  return result
}

/// The lowest row of `rect` in `image` with a pixel other than `background`, or -1 when there is none.
private func lowestInkRow(in rect: CGRect, of image: CGImage, background: RGB) -> Int {
  let all = pixels(of: image)
  for y in stride(from: Int(rect.maxY) - 1, through: Int(rect.minY), by: -1) {
    for x in Int(rect.minX)..<Int(rect.maxX) {
      let offset = (y * all.width + x) * 4
      if RGB(r: all.bytes[offset], g: all.bytes[offset + 1], b: all.bytes[offset + 2]) != background { return y }
    }
  }
  return -1
}

/// The lowest ink row of `text` in `font`, drawn black on white with its baseline at row 100 of a bitmap tall enough
/// that nothing is clipped.
private func unclippedLowestInkRow(_ text: String, font: NSFont) -> Int {
  let context = bitmap(width: 600, height: 200)
  context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 600, height: 200))
  let attributes: [NSAttributedString.Key: Any] = [
    NSAttributedString.Key(kCTFontAttributeName as String): font,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
  ]
  let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
  context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
  context.textPosition = CGPoint(x: 10, y: 100)
  CTLineDraw(line, context)
  let image = context.makeImage()!
  return lowestInkRow(
    in: CGRect(x: 0, y: 0, width: 600, height: 200), of: image, background: RGB(r: 255, g: 255, b: 255))
}

/// Whether each channel of `color` lies between those of `a` and `b`, give or take 1 for rounding.
private func lies(_ color: RGB, between a: RGB, and b: RGB) -> Bool {
  func within(_ c: UInt8, _ a: UInt8, _ b: UInt8) -> Bool {
    Int(c) >= Int(min(a, b)) - 1 && Int(c) <= Int(max(a, b)) + 1
  }
  return within(color.r, a.r, b.r) && within(color.g, a.g, b.g) && within(color.b, a.b, b.b)
}

@Suite struct LinkFooterRenderTests {
  @Test func theFooterIsASmallRoundedBoxInTheBarsColoursWithinItsMaxWidth() {
    for (_, theme) in ChromeRendererTests.fallbacks {
      let image = ChromeRenderer.linkFooter(
        destination: "https://example.com/x", hint: "⌘-click to open", maxWidthPx: 900, theme: theme, scale: 2)
      #expect(image.width > 100 && image.width <= 900)
      #expect(image.height > 20 && image.height < 80)
      let bytes = pixels(of: image).bytes
      // The corner is transparent, the middle of the left edge is the border and the inside is the bar's background.
      #expect(bytes[3] == 0)
      #expect(pixel(image, x: 0, y: image.height / 2) == theme.border)
      #expect(pixel(image, x: 3, y: image.height / 2) == theme.background)
    }
  }

  @Test func aDestinationTooLongForTheMaxWidthMakesABoxAtThatWidth() {
    let image = ChromeRenderer.linkFooter(
      destination: "https://example.com/" + String(repeating: "long/", count: 60), hint: "⌘-click to open",
      maxWidthPx: 500, theme: .fallbackDark, scale: 2)
    #expect(image.width <= 500 && image.width > 450)
  }

  /// With Cmd held the hint is drawn in the accent colour; without it the footer has no accent at all.
  @Test func theHintLightsUpInTheAccentWhileCmdIsHeld() {
    let theme = Theme.fallbackDark
    func accentPixels(_ active: Bool) -> Int {
      let image = ChromeRenderer.linkFooter(
        destination: "https://example.com", hint: "⌘-click to open", hintActive: active, maxWidthPx: 900, theme: theme,
        scale: 2)
      let bytes = pixels(of: image).bytes
      var count = 0
      for i in stride(from: 0, to: bytes.count, by: 4)
      where abs(Int(bytes[i]) - Int(theme.accent.r)) < 24 && abs(Int(bytes[i + 1]) - Int(theme.accent.g)) < 24
        && abs(Int(bytes[i + 2]) - Int(theme.accent.b)) < 24 && bytes[i + 3] > 200
      {
        count += 1
      }
      return count
    }
    #expect(accentPixels(false) == 0)
    #expect(accentPixels(true) > 50)
  }
}
