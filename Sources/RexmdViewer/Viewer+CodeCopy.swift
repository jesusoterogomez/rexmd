import AppKit
import RexmdLayout
import RexmdScroll

/// The viewer's code block copy button state: the block under the pointer, whether the pointer is on its button, and the
/// block the reader last copied.
struct CodeCopyHover {
  /// The page the hovered block is on; nil with no block hovered.
  weak var page: Page?
  /// The hovered code block's number in page order, nil for none (the pointer is elsewhere, or a selection drag is on).
  var block: Int?
  /// Whether the pointer is on the button, which then shows hovered and takes the pointer's clicks.
  var isOverButton = false
  /// The page and view offset the hover was last worked out for, so a frame looks again only when they changed.
  var basis: HoverBasis?
  /// The block copied by the last click on a button, and when: its button shows a check mark and `Copied` for a moment.
  var copied: (page: ObjectIdentifier, block: Int, at: Double)?
}

/// How the copy button looks at time `now`: `copied` for `CodeCopyButton.copiedSeconds` after a click at `copiedAt`, else
/// `hover` while the pointer is on it, else `normal`.
public func codeCopyState(isOverButton: Bool, copiedAt: Double?, now: Double) -> CodeCopyState {
  if let copiedAt, now >= copiedAt, now - copiedAt < CodeCopyButton.copiedSeconds { return .copied }
  return isOverButton ? .hover : .normal
}

/// Copying a code block with the button that shows in its corner while the pointer is over it.
extension Viewer {
  /// The page offset the tiles are drawn at: the button moves with them.
  private var shownOffsetPx: Double { (scroll.clampedOffset + scroll.overscroll).rounded() }

  /// The button's square in the pane, nil while no block is hovered or too little of it shows to hold the button.
  func codeCopyButtonRect() -> CGRect? {
    guard let block = codeCopy.block, let page = activePage, page === codeCopy.page, let geometry,
      let box = page.codeBlockBox(block)
    else { return nil }
    let top = Double(geometry.viewTopPx)
    return CodeCopyButton.rect(
      box: box.offsetBy(dx: 0, dy: top - shownOffsetPx), viewTopPx: top, viewBottomPx: top + Double(geometry.viewHeightPx),
      scale: scale)
  }

  /// A motion report with no button held, or a press, at (`x`, `y`): finds the code block under the pointer.
  func updateCodeCopyHover(x: Int, y: Int) {
    guard barPointer.panel == nil, selecting.drag == nil, diagramViewer == nil, isShowingPage, let page = activePage else {
      setCodeCopyHover(nil, on: nil, pointer: (x, y))
      return
    }
    codeCopy.basis = HoverBasis(page: ObjectIdentifier(page), offset: Int(scroll.offset.rounded()))
    let block = pagePoint(x: x, y: y).flatMap { page.codeBlock(atX: $0.x, y: $0.y) }
    setCodeCopyHover(block, on: page, pointer: (x, y))
  }

  /// Once a frame: looks for the block under the still pointer again when the page or the view's offset changed (a scroll,
  /// a new page), and drops the hover when the pointer left the pane or a selection drag started. Costs a comparison
  /// while the pointer is over no block.
  func stepCodeCopyHover() {
    guard selecting.drag == nil, barPointer.panel == nil, diagramViewer == nil, isShowingPage, let page = activePage,
      let pointer = links.pointer
    else {
      if codeCopy.block != nil { setCodeCopyHover(nil, on: nil, pointer: nil) }
      codeCopy.basis = nil
      return
    }
    let basis = HoverBasis(page: ObjectIdentifier(page), offset: Int(scroll.offset.rounded()))
    guard basis != codeCopy.basis else { return }
    updateCodeCopyHover(x: pointer.x, y: pointer.y)
  }

  private func setCodeCopyHover(_ block: Int?, on page: Page?, pointer: (x: Int, y: Int)?) {
    codeCopy.page = block == nil ? nil : page
    codeCopy.block = block
    let isOver = pointer.flatMap { point in codeCopyButtonRect()?.contains(CGPoint(x: point.x, y: point.y)) } ?? false
    let overWide = block.flatMap { block in page.map { $0.isWideDiagram(block) } } ?? false
    guard isOver != codeCopy.isOverButton || overWide != codeScroll.overWideDiagram else { return }
    codeCopy.isOverButton = isOver
    codeScroll.overWideDiagram = overWide
    // The pointer is the default arrow over the button, and the open hand over a wide diagram.
    setPointer(text: barPointer.overPage)
  }

  /// A press at (`x`, `y`) on the button copies the block and shows `Copied`; on a diagram's button it opens the diagram
  /// viewer. Returns whether the press was on the button, so that it never starts a selection, follows a link or moves
  /// the page.
  func pressCodeCopyButton(x: Int, y: Int) -> Bool {
    updateCodeCopyHover(x: x, y: y)
    guard codeCopy.isOverButton, let page = activePage, let block = codeCopy.block else { return false }
    if page.isDiagram(block) {
      openDiagramViewer(on: page, block: block)
    } else if let text = page.codeBlockText(block), !text.isEmpty {
      writeToPasteboard(text)
      codeCopy.copied = (ObjectIdentifier(page), block, monotonicSeconds())
      noteCodeInput()
    }
    return true
  }

  /// What the button shows at time `t`; nil (no button) when no block is hovered, a notice replaces the page, or too little
  /// of the block shows.
  func codeCopySpecShown(notice: String?, at t: Double) -> CodeCopySpec? {
    guard notice == nil, codeCopyButtonRect() != nil, let page = codeCopy.page, let block = codeCopy.block else {
      return nil
    }
    var copiedAt: Double?
    if let copied = codeCopy.copied {
      if t - copied.at >= CodeCopyButton.copiedSeconds {
        codeCopy.copied = nil
      } else if copied.page == ObjectIdentifier(page), copied.block == block {
        copiedAt = copied.at
      }
    }
    return CodeCopySpec(
      state: codeCopyState(isOverButton: codeCopy.isOverButton, copiedAt: copiedAt, now: t),
      icon: page.isDiagram(block) ? .expand : .copy, theme: theme, scale: scale)
  }
}
