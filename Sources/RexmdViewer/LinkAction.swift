import Foundation
import RexmdLayout

/// What the viewer does for a followed link, once it is resolved against the file shown.
public enum LinkAction: Equatable, Sendable {
  case nothing
  /// Scroll to the heading with this slug on the page shown.
  case scrollToAnchor(String)
  /// A link to the file shown, with no anchor: scroll to its top.
  case scrollToTop
  /// Show another Markdown file in the pane, at the heading `anchor` or else its top.
  case openFile(URL, anchor: String?)
  /// Hand a URL or a file path to Rex to open.
  case openExternally(String)
  /// Do nothing but log this.
  case refuse(String)
}

/// The action for `target` while `file` is shown. A link to the file shown is a jump within it; a file that is missing,
/// or that would run something when opened, is refused (logged only, nothing shows).
public func linkAction(for target: LinkTarget, shownFile file: URL) -> LinkAction {
  switch target {
  case .nothing: return .nothing
  case .anchor(let slug): return .scrollToAnchor(slug)
  case .markdown(let url, let anchor):
    guard url.path == file.path else { return .openFile(url, anchor: anchor) }
    return anchor.map { .scrollToAnchor($0) } ?? .scrollToTop
  case .missing(let url): return .refuse("link to \(url.path): no such file")
  case .external(let text):
    if text.hasPrefix("/"), runnableExtensions.contains(URL(fileURLWithPath: text).pathExtension.lowercased()) {
      return .refuse("link to \(text): not opened, as opening it would run it")
    }
    return .openExternally(text)
  }
}

/// A press on a link, kept until the button comes up.
public struct LinkPress: Equatable, Sendable {
  public var link: PageLink
  public var x: Int
  public var y: Int

  public init(link: PageLink, x: Int, y: Int) {
    self.link = link
    self.x = x
    self.y = y
  }
}

/// Whether a release at (`x`, `y`) over the link `releasedOn` completes a click on the pressed link: the button came up
/// on the same link, within `slopPx` of where it went down. A drag, which selects text, does neither.
public func isLinkClick(press: LinkPress?, releaseX x: Int, releaseY y: Int, releasedOn: PageLink?, slopPx: Int) -> Bool {
  guard let press, let releasedOn, releasedOn == press.link else { return false }
  return abs(x - press.x) <= slopPx && abs(y - press.y) <= slopPx
}
