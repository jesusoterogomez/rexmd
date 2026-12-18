import Foundation
import RexmdDocument
import RexmdLayout
import Testing

@MainActor @Suite struct DrawnColumnsTests {
  @Test func aWidePageDrawsOnlyItsColumnAndAMarginEitherSide() {
    #expect(drawnColumns(widthPx: 4560, contentX: 1520, contentWidth: 1520, marginPx: 56) == 1464..<3096)
  }

  @Test func aPageNoWiderThanItsColumnAndMarginsDrawsItsWholeWidth() {
    #expect(drawnColumns(widthPx: 1200, contentX: 56, contentWidth: 1088, marginPx: 56) == 0..<1200)
    // Rounding can leave the column a pixel off centre; the columns still stay inside the page.
    #expect(drawnColumns(widthPx: 1201, contentX: 56, contentWidth: 1089, marginPx: 57) == 0..<1201)
  }

  @Test func theColumnsNeverLeaveThePageAndAreNeverEmpty() {
    #expect(drawnColumns(widthPx: 100, contentX: 80, contentWidth: 200, marginPx: 10) == 70..<100)
    #expect(drawnColumns(widthPx: 100, contentX: -20, contentWidth: 10, marginPx: 0) == 0..<1)
    #expect(drawnColumns(widthPx: 1, contentX: 0, contentWidth: 1, marginPx: 0) == 0..<1)
  }

  @Test func aPreviewPageReportsItsColumnAndTheRawPageItsTextsColumns() {
    let document = parseMarkdown(Data("# Title\n\nSome words.\n".utf8))
    let metrics = LayoutMetrics(widthPx: 4560, scale: 2, zoom: 1)
    let preview = Page(
      preview: document, theme: .fallbackDark, metrics: metrics, images: NoImages(), highlights: HighlightStore())
    // A 760 pt column at scale 2, centred, with the 28 pt margin either side.
    #expect(preview.drawnColumns == 1464..<3096)
    // The raw page from its left edge through its widest line (RawColumnsTests).
    let raw = Page(raw: document, theme: .fallbackDark, metrics: metrics)
    #expect(raw.drawnColumns.lowerBound == 0 && raw.drawnColumns.count < 600)
    let narrow = Page(
      preview: document, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
      images: NoImages(), highlights: HighlightStore())
    #expect(narrow.drawnColumns == 0..<1200)
  }
}
