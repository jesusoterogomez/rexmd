import AppKit

/// Where a sideways swipe means something to the page, for the viewer's swipe guard: diagrams, drawn or waiting to be,
/// and code blocks that scroll sideways.
extension Page {
  /// The page rects (`codeBlockBox`) of the drawn diagrams, wide or not, and of the code blocks wider than their box,
  /// that are laid out and reach into the band from `minY` to `maxY`, in page order. Never lays out; looks at only the
  /// blocks near the band.
  public func swipeTargetRects(fromY minY: Double, toY maxY: Double) -> [CGRect] {
    // The laid-out boxes, then the first of them that starts below the band. Boxes are in page order and do not
    // overlap, so their tops and bottoms both grow with their number.
    let laid = firstBox { codeBoxes[$0].characters.location >= laidCharacters }
    let end = firstBox(below: laid) { index in
      if let rect = codeBoxRect(index) { return Double(rect.minY) > maxY }
      return Double(textTop + lineFragment(ofCharacter: codeBoxes[index].characters.location).minY) > maxY
    }
    var rects: [CGRect] = []
    var index = end - 1
    while index >= 0 {
      defer { index -= 1 }
      guard let rect = codeBoxRect(index) else { continue }
      if Double(rect.maxY) < minY { break }
      let box = codeBoxes[index]
      if box.diagram != nil || codeScrollRange(of: box) > 0 { rects.append(rect) }
    }
    // A diagram still waiting to be drawn shows as a placeholder, which is no code box; it is a diagram all the same.
    let pending = pendingDiagramRects().filter { Double($0.maxY) >= minY && Double($0.minY) <= maxY }
    return (rects.reversed() + pending).sorted { $0.minY < $1.minY }
  }

  /// The first box number, below `limit` (all of them by default), for which `isPast` holds; `limit` when none does.
  /// `isPast` must hold for every box after one it holds for.
  private func firstBox(below limit: Int? = nil, where isPast: (Int) -> Bool) -> Int {
    var low = 0, high = limit ?? codeBoxes.count
    while low < high {
      let middle = (low + high) / 2
      if isPast(middle) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
