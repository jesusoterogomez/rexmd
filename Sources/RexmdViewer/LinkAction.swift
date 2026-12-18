import Foundation
import RexmdLayout
import UniformTypeIdentifiers

/// What the viewer does for a followed link, once it is resolved against the file shown.
public enum LinkAction: Equatable, Sendable {
  case nothing
  /// Scroll to the heading with this slug on the page shown.
  case scrollToAnchor(String)
  /// A link to the file shown, with no anchor: scroll to its top.
  case scrollToTop
  /// Open another Markdown file in a new pane beside this one, at its top.
  case openInNewPane(URL)
  /// Hand a URL or a file path to Rex to open.
  case openExternally(String)
  /// Do nothing but log this.
  case refuse(String)

  /// Whether a click follows it only with Cmd held: it leaves this page, so a plain click does nothing.
  public var needsCommand: Bool {
    switch self {
    case .openInNewPane, .openExternally: true
    case .nothing, .scrollToAnchor, .scrollToTop, .refuse: false
    }
  }
}

/// The action for `target` while `file` is shown. A link to the file shown is a jump within it. Refused (logged, and
/// the bar says it was not opened): a file that is missing, or that could run something when opened (`inspect` gives
/// the reason, `whyOpeningRuns` by default), and a URL that is not `http`, `https` or `mailto` (`whyURLIsRefused`).
public func linkAction(
  for target: LinkTarget, shownFile file: URL, inspect: (URL) -> String? = whyOpeningRuns(fileAt:)
) -> LinkAction {
  switch target {
  case .nothing: return .nothing
  case .anchor(let slug): return .scrollToAnchor(slug)
  case .markdown(let url, let anchor):
    guard url.path == file.path else { return .openInNewPane(url) }
    return anchor.map { .scrollToAnchor($0) } ?? .scrollToTop
  case .missing(let url): return .refuse("link to \(url.path): no such file")
  case .external(let text):
    // A path, absolute and standardized, starts with one slash; `//host/x` is a URL with no scheme.
    guard text.hasPrefix("/"), !text.hasPrefix("//") else {
      if let reason = whyURLIsRefused(text) { return .refuse("link to \(text): not opened, as \(reason)") }
      return .openExternally(text)
    }
    if let reason = inspect(URL(fileURLWithPath: text)) {
      return .refuse("link to \(text): not opened, as opening it could run something (\(reason))")
    }
    return .openExternally(text)
  }
}

/// The URL schemes a link may open: web pages and new mail. Any other could start an app with arguments the document
/// chose (`vscode:`, `zoommtg:`, `x-apple.systempreferences:`), run script (`javascript:`, `data:`), or reach a
/// share or a host (`smb:`, `ssh:`, `vnc:`).
let openableSchemes: Set<String> = ["http", "https", "mailto"]

/// Why the URL `text` is not opened, or nil when it may be: its scheme is not in `openableSchemes`, or it is an `http`
/// or `https` URL with no host.
func whyURLIsRefused(_ text: String) -> String? {
  let refusal = "only http, https and mailto links open"
  guard let scheme = scheme(of: text), openableSchemes.contains(scheme), let url = URL(string: text) else {
    return refusal
  }
  if scheme != "mailto", url.host?.isEmpty ?? true { return refusal + ", with a host" }
  return nil
}

private func runnableExtensionReason(_ url: URL) -> String? {
  let name = url.pathExtension.lowercased()
  return runnableExtensions.contains(name) ? "a .\(name) file" : nil
}

/// The types of file that run, install or point at something else when opened. `public.stored-url` covers `.url`
/// files, and `com.apple.internet-location` covers `.webloc`, `.inetloc` and `.fileloc`, which can point at an app.
private let runnableTypes: [UTType] =
  [.executable, .applicationBundle, .application, .script, .shellScript, .package, .bundle]
  + ["com.apple.internet-location", "public.stored-url"].compactMap { UTType($0) }

/// Why opening the file at `url` could run something, or nil when it would not. A symbolic link is followed first. A
/// folder, a package or bundle (an app, a `.prefPane`, a `.scptd`), any regular file with an execute bit, a file whose
/// type is an executable, script, package or internet location, and a file whose name ends in one of
/// `runnableExtensions` (the link's or its target's) could; so could a file that cannot be inspected.
public func whyOpeningRuns(fileAt url: URL) -> String? {
  let resolved = url.resolvingSymlinksInPath()
  if let reason = runnableExtensionReason(url) ?? runnableExtensionReason(resolved) { return reason }
  let keys: Set<URLResourceKey> = [
    .isDirectoryKey, .isPackageKey, .isApplicationKey, .isRegularFileKey, .isExecutableKey, .contentTypeKey,
  ]
  guard let values = try? resolved.resourceValues(forKeys: keys) else { return "it could not be inspected" }
  if values.isApplication == true { return "an application" }
  if values.isPackage == true { return "a package" }
  if values.isDirectory == true { return "a folder" }
  if values.isRegularFile != true { return "not a regular file" }
  if values.isExecutable == true { return "an executable file" }
  if let type = values.contentType, let runnable = runnableTypes.first(where: { type.conforms(to: $0) }) {
    return "of type \(runnable.identifier)"
  }
  return nil
}

/// Whether a click with Cmd held or not (`command`, as at the press) carries out `action`: a jump within the page
/// does either way; what leaves the page needs Cmd.
public func clickFollows(_ action: LinkAction, command: Bool) -> Bool {
  command || !action.needsCommand
}

/// A press on a link, kept until the button comes up. `command` is whether Cmd was held at the press.
public struct LinkPress: Equatable, Sendable {
  public var link: PageLink
  public var x: Int
  public var y: Int
  public var command: Bool

  public init(link: PageLink, x: Int, y: Int, command: Bool = false) {
    self.link = link
    self.x = x
    self.y = y
    self.command = command
  }
}

/// Whether a release at (`x`, `y`) over the link `releasedOn` completes a click on the pressed link: the button came up
/// on the same link, within `slopPx` of where it went down. A drag, which selects text, does neither.
public func isLinkClick(press: LinkPress?, releaseX x: Int, releaseY y: Int, releasedOn: PageLink?, slopPx: Int) -> Bool {
  guard let press, let releasedOn, releasedOn == press.link else { return false }
  return abs(x - press.x) <= slopPx && abs(y - press.y) <= slopPx
}
