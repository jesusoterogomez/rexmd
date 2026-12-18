import Foundation
import RexmdScroll

/// What following a link does.
public enum LinkTarget: Equatable, Sendable {
  /// An empty destination: nothing to follow.
  case nothing
  /// A heading of the page shown, by its slug (percent-decoded).
  case anchor(String)
  /// A Markdown file, opened in the pane, at the heading `anchor` or else at its top.
  case markdown(file: URL, anchor: String?)
  /// Anything else that exists: a URL, or the absolute path of a file that is not Markdown. Handed to Rex to open.
  case external(String)
  /// A relative or absolute path to a file that is not there.
  case missing(URL)
}

/// The file extensions (lower case) of the Markdown files a link opens in the viewer.
let markdownExtensions: Set<String> = ["md", "markdown"]

/// File extensions (lower case) that run, install or point at something when opened: a link to one is not followed.
/// The second check after the file's own type (`whyOpeningRuns`), for files whose type the system does not know.
let runnableExtensions: Set<String> = [
  "app", "command", "sh", "tool", "pkg", "mpkg", "dmg", "scpt", "scptd", "applescript", "workflow", "terminal", "jar",
  "exe", "bat", "bash", "zsh", "csh", "ksh", "fish", "action", "py", "rb", "pl", "php", "fileloc", "inetloc", "webloc",
  "url", "prefpane", "mobileconfig", "configprofile", "shortcut", "saver", "kext", "osax", "plugin", "bundle", "appex",
  "xpc", "framework", "qlgenerator", "mdimporter", "service",
]

/// What the link `destination`, as written in the Markdown file `file`, leads to.
///
/// `#slug` is an anchor in the same file. A destination with a scheme (`https:`, `mailto:`) is external; `file:` URLs
/// are read as paths. Any other destination is a path, percent-decoded, with a `?query` dropped and an optional
/// `#anchor`: relative to `file`'s folder (so `../` works), or absolute, or `~/`. A path to a Markdown file (`.md`,
/// `.markdown`) is `.markdown`; to another file, `.external` with its absolute path; to nothing, `.missing`.
/// `fileExists` says whether a file is there.
public func resolveLink(_ destination: String, relativeTo file: URL, fileExists: (URL) -> Bool) -> LinkTarget {
  let text = destination.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !text.isEmpty else { return .nothing }
  if text.hasPrefix("#") {
    let slug = decoded(String(text.dropFirst()))
    return slug.isEmpty ? .nothing : .anchor(slug)
  }
  var path = text, fragment: String?
  if let scheme = scheme(of: text) {
    guard scheme == "file", let url = URL(string: text), url.isFileURL else { return .external(text) }
    path = url.path
    fragment = url.fragment
  } else if text.hasPrefix("//") {
    return .external(text)
  } else {
    if let hash = text.firstIndex(of: "#") {
      path = String(text[..<hash])
      fragment = String(text[text.index(after: hash)...])
    }
    if let query = path.firstIndex(of: "?") { path = String(path[..<query]) }
    path = decoded(path)
  }
  let anchor = fragment.map(decoded).flatMap { $0.isEmpty ? nil : $0 }
  guard !path.isEmpty else { return anchor.map { .anchor($0) } ?? .nothing }
  if path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst() }
  let url =
    (path.hasPrefix("/")
    ? URL(fileURLWithPath: path) : URL(fileURLWithPath: path, relativeTo: file.deletingLastPathComponent()))
    .standardizedFileURL
  guard fileExists(url) else { return .missing(url) }
  if markdownExtensions.contains(url.pathExtension.lowercased()) { return .markdown(file: url, anchor: anchor) }
  return .external(url.path)
}

/// The scheme of `text` (lower case) when it starts with one: a letter, then letters, digits, `+`, `-` or `.`, then a
/// colon, and at least two characters long, so a Windows drive letter is not one.
private func scheme(of text: String) -> String? {
  guard let colon = text.firstIndex(of: ":") else { return nil }
  let name = text[..<colon]
  guard name.count >= 2, let first = name.first, first.isASCII, first.isLetter,
    name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
  else { return nil }
  return name.lowercased()
}

private func decoded(_ text: String) -> String { text.removingPercentEncoding ?? text }

/// What the link footer says while the pointer is over a link to `target`: an anchor as `#slug`, a file as its home-relative
/// path (with `#anchor`), a URL as written. `destination` is the link as written, shown when there is no better text.
public func linkStatusText(for target: LinkTarget, destination: String, home: String) -> String {
  switch target {
  case .nothing: return destination
  case .anchor(let slug): return "#" + slug
  case .markdown(let file, let anchor): return homeRelativePath(file.path, home: home) + (anchor.map { "#" + $0 } ?? "")
  case .external(let text): return text.hasPrefix("/") ? homeRelativePath(text, home: home) : text
  case .missing(let url): return homeRelativePath(url.path, home: home)
  }
}
