import Foundation
import RexmdLayout
import RexmdScroll
import RexmdTerminal
@testable import RexmdViewer
import Testing

@Suite struct LinkResolutionTests {
  let file = URL(fileURLWithPath: "/docs/guide/intro.md")

  /// Files that exist, as `fileExists` answers.
  func resolve(_ destination: String, existing: [String] = []) -> LinkTarget {
    let present = Set(existing)
    return resolveLink(destination, relativeTo: file) { present.contains($0.path) }
  }

  @Test func anAnchorIsAnAnchorOfThisFileDecoded() {
    #expect(resolve("#usage") == .anchor("usage"))
    #expect(resolve("#caf%C3%A9-menu") == .anchor("café-menu"))
    #expect(resolve("#") == .nothing)
    #expect(resolve("") == .nothing)
    #expect(resolve("  ") == .nothing)
  }

  @Test func aRelativeMarkdownFileIsResolvedAgainstTheCurrentFilesFolder() {
    #expect(
      resolve("second.md", existing: ["/docs/guide/second.md"]) == .markdown(file: URL(fileURLWithPath: "/docs/guide/second.md"), anchor: nil))
    #expect(
      resolve("notes/deep.md", existing: ["/docs/guide/notes/deep.md"])
        == .markdown(file: URL(fileURLWithPath: "/docs/guide/notes/deep.md"), anchor: nil))
    #expect(
      resolve("./a.markdown#part", existing: ["/docs/guide/a.markdown"])
        == .markdown(file: URL(fileURLWithPath: "/docs/guide/a.markdown"), anchor: "part"))
  }

  @Test func dotDotLeavesTheFolder() {
    #expect(
      resolve("../README.md", existing: ["/docs/README.md"])
        == .markdown(file: URL(fileURLWithPath: "/docs/README.md"), anchor: nil))
    #expect(
      resolve("../../top.MD#x", existing: ["/top.MD"]) == .markdown(file: URL(fileURLWithPath: "/top.MD"), anchor: "x"))
  }

  @Test func pathsAreDecodedAndQueriesDropped() {
    #expect(
      resolve("my%20page.md#a%20b", existing: ["/docs/guide/my page.md"])
        == .markdown(file: URL(fileURLWithPath: "/docs/guide/my page.md"), anchor: "a b"))
    #expect(
      resolve("a.md?plain=1", existing: ["/docs/guide/a.md"])
        == .markdown(file: URL(fileURLWithPath: "/docs/guide/a.md"), anchor: nil))
  }

  @Test func theSameFileWithAnAnchorStaysOnThePage() {
    #expect(linkAction(for: resolve("intro.md#top", existing: ["/docs/guide/intro.md"]), shownFile: file) == .scrollToAnchor("top"))
    #expect(linkAction(for: resolve("intro.md", existing: ["/docs/guide/intro.md"]), shownFile: file) == .scrollToTop)
    #expect(linkAction(for: resolve("?x=1#top"), shownFile: file) == .scrollToAnchor("top"))
  }

  @Test func absolutePathsAndFileURLs() {
    #expect(
      resolve("/other/x.md", existing: ["/other/x.md"]) == .markdown(file: URL(fileURLWithPath: "/other/x.md"), anchor: nil))
    #expect(
      resolve("file:///other/x.md#y", existing: ["/other/x.md"])
        == .markdown(file: URL(fileURLWithPath: "/other/x.md"), anchor: "y"))
  }

  @Test func aMissingFileIsMissing() {
    #expect(resolve("gone.md") == .missing(URL(fileURLWithPath: "/docs/guide/gone.md")))
    #expect(resolve("../img/gone.png") == .missing(URL(fileURLWithPath: "/docs/img/gone.png")))
    guard case .refuse = linkAction(for: resolve("gone.md"), shownFile: file) else {
      Issue.record("a missing file should be refused")
      return
    }
  }

  @Test func schemesAreExternal() {
    for text in ["https://example.com/a?b#c", "http://x.org", "mailto:a@b.c", "tel:+123", "obsidian://open?vault=x"] {
      #expect(resolve(text) == .external(text), "\(text)")
    }
  }

  /// Only web and mail links leave the page: every other scheme could start an app, run a script or reach a share.
  @Test func onlyHttpHttpsAndMailtoOpen() {
    for text in [
      "https://example.com/a?b#c", "http://x.org", "HTTPS://EXAMPLE.COM/", "mailto:a@b.c", "MailTo:a@b.c?subject=hi",
    ] {
      #expect(linkAction(for: resolve(text), shownFile: file) == .openExternally(text), "\(text)")
    }
    for text in [
      "javascript:alert(1)", "JavaScript:alert(1)", "data:text/html,<script>alert(1)</script>",
      "vbscript:msgbox", "vscode://file/etc/passwd", "zoommtg://zoom.us/join?confno=1",
      "x-apple.systempreferences:com.apple.preference.security", "ssh://host", "smb://server/share", "afp://server",
      "vnc://host", "ftp://host/file", "tel:+123", "facetime:a@b.c", "obsidian://open?vault=x", "itms-services://?x",
      "help:anchor=x", "applescript://com.apple.scripteditor?action=new&script=x", "//example.com/x",
      "https:", "https://", "http:/no-host", "https:example.com",
    ] {
      guard case .refuse(let message) = linkAction(for: resolve(text), shownFile: file) else {
        Issue.record("\(text) should be refused, got \(linkAction(for: resolve(text), shownFile: file))")
        continue
      }
      #expect(message.contains("only http, https and mailto links open"), "\(message)")
    }
  }

  /// Rex treats an argument that names a file in its working folder as that file, so `rex open` runs in `/`, where a
  /// URL such as `https://host/x` cannot name a file a cloned repository put beside the document.
  @Test func rexOpenRunsInTheRootFolder() {
    let run = rexOpenInvocation("https://example.com/x.command")
    #expect(run.arguments == ["open", "https://example.com/x.command"])
    #expect(run.directory.path == "/")
  }

  /// A refusal names the destination in the viewer log: as one line, however the destination was written.
  @Test func aRefusalIsLoggedAsOneLine() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-log-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = directory.appendingPathComponent("viewer.log")
    guard case .refuse(let message) = linkAction(for: resolve("vscode://x\n[1] forged"), shownFile: file) else {
      Issue.record("not refused")
      return
    }
    ViewerLog.write(message, to: log)
    let text = try String(contentsOf: log, encoding: .utf8)
    #expect(text.split(separator: "\n").count == 1 && text.contains("vscode://x\\n[1] forged"))
    #expect(try FileManager.default.attributesOfItem(atPath: log.path)[.posixPermissions] as? Int == 0o600)
  }

  /// The footer shows control characters, bidi overrides and other invisible format characters escaped, so a
  /// destination cannot pass for another; the text and emoji around them are kept.
  @Test func theFooterShowsInvisibleCharactersEscaped() {
    #expect(visibleText("https://example.com/\u{202E}fdp.exe") == "https://example.com/%E2%80%AEfdp.exe")
    #expect(visibleText("a\u{0007}b\u{000A}c\u{007F}d\u{0085}e") == "a%07b%0Ac%7Fd%C2%85e")
    for invisible in ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{2066}", "\u{2067}",
      "\u{2068}", "\u{2069}", "\u{061C}", "\u{200B}", "\u{FEFF}", "\u{2028}", "\u{2029}", "\u{00AD}"]
    {
      #expect(!visibleText("x\(invisible)y").unicodeScalars.contains { $0 == invisible.unicodeScalars.first! })
    }
    #expect(visibleText("café 👩‍💻 — ok") == "café 👩‍💻 — ok")
    // Through the footer's text: a URL as written, and a file whose name was decoded from the link.
    #expect(
      linkStatusText(for: resolve("https://a.b/\u{202E}x"), destination: "https://a.b/\u{202E}x", home: "/Users/j")
        == "https://a.b/%E2%80%AEx")
    let decoded = "/docs/guide/a\u{202E}fdp.txt"
    #expect(
      linkStatusText(for: resolve("a%E2%80%AEfdp.txt", existing: [decoded]), destination: "a%E2%80%AEfdp.txt",
        home: "/Users/j") == "/docs/guide/a%E2%80%AEfdp.txt")
    #expect(linkStatusText(for: resolve("#a%E2%80%8Fb"), destination: "#a%E2%80%8Fb", home: "/Users/j") == "#a%E2%80%8Fb")
  }

  /// These paths do not exist: the inspection of the file is replaced (`LinkSafetyTests` checks real files).
  @Test func otherFilesThatExistAreOpenedByTheirPath() {
    #expect(resolve("../report.pdf", existing: ["/docs/report.pdf"]) == .external("/docs/report.pdf"))
    #expect(
      linkAction(for: resolve("report.pdf", existing: ["/docs/guide/report.pdf"]), shownFile: file, inspect: { _ in nil })
        == .openExternally("/docs/guide/report.pdf"))
    // A file that cannot be inspected is not opened.
    guard case .refuse = linkAction(for: resolve("report.pdf", existing: ["/docs/guide/report.pdf"]), shownFile: file)
    else {
      Issue.record("a file that cannot be inspected should be refused")
      return
    }
  }

  @Test func filesThatWouldRunAreNotOpened() {
    for name in ["setup.command", "tool.sh", "Thing.app", "x.pkg"] {
      let target = resolve(name, existing: ["/docs/guide/\(name)"])
      guard case .refuse = linkAction(for: target, shownFile: file) else {
        Issue.record("\(name) should be refused")
        continue
      }
    }
  }

  @Test func theBarShowsWhereALinkLeads() {
    func status(_ destination: String, existing: [String] = []) -> String {
      linkStatusText(for: resolve(destination, existing: existing), destination: destination, home: "/Users/someone")
    }
    #expect(status("#usage") == "#usage")
    #expect(status("https://example.com/x") == "https://example.com/x")
    #expect(status("../a.md#b", existing: ["/docs/a.md"]) == "/docs/a.md#b")
    let home = URL(fileURLWithPath: "/Users/someone/notes/page.md")
    #expect(
      linkStatusText(for: .markdown(file: home, anchor: nil), destination: "page.md", home: "/Users/someone")
        == "~/notes/page.md")
  }

  @Test func theSystemOpensAURLOrAFile() {
    #expect(systemURL(forTarget: "https://example.com/a")?.absoluteString == "https://example.com/a")
    #expect(systemURL(forTarget: "/docs/a b.pdf")?.path == "/docs/a b.pdf")
  }

  /// A `rex open` that ran past its time may have opened the target already: it is only logged, never opened again.
  @Test func onlyAFailedRexOpenFallsBackToTheSystem() {
    #expect(openFallback(after: .finished(status: 0, byExit: true, standardError: "")) == .none)
    #expect(openFallback(after: .timedOut(standardError: "")) == .log)
    #expect(openFallback(after: .finished(status: 1, byExit: true, standardError: "no client")) == .openWithSystem)
    #expect(openFallback(after: .finished(status: 9, byExit: false, standardError: "")) == .openWithSystem)
    #expect(openFallback(after: .notStarted(reason: "x")) == .openWithSystem)
  }

  /// The opener is injected, so following links in a test never opens anything.
  @Test func anInjectedOpenerReceivesWhatTheActionOpens() {
    final class Recorder: @unchecked Sendable {
      var opened: [String] = []
    }
    let recorder = Recorder()
    let opener = LinkOpener { recorder.opened.append($0) }
    for destination in ["https://example.com", "gone.md", "#x", "../a.pdf"] {
      let target = resolve(destination, existing: ["/docs/a.pdf"])
      if case .openExternally(let text) = linkAction(for: target, shownFile: file, inspect: { _ in nil }) {
        opener.open(text)
      }
    }
    #expect(recorder.opened == ["https://example.com", "/docs/a.pdf"])
  }
}

/// Links to real files in a temporary folder made by each test. Nothing is ever opened: only the action is checked.
@Suite struct LinkSafetyTests {
  let folder: URL
  let shown: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-links-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    shown = folder.appendingPathComponent("README.md")
    try "# Read me\n".write(to: shown, atomically: true, encoding: .utf8)
  }

  /// Makes `name` in the folder: a file with `contents`, executable when `executable`.
  @discardableResult func file(_ name: String, _ contents: String = "x\n", executable: Bool = false) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try contents.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
    return url
  }

  /// Makes the folder `name` with an `Info.plist` inside, as a bundle has.
  @discardableResult func bundle(_ name: String) throws -> URL {
    try file("\(name)/Contents/Info.plist", "<plist version=\"1.0\"><dict/></plist>\n")
    return folder.appendingPathComponent(name)
  }

  func action(_ destination: String) -> LinkAction {
    let target = resolveLink(destination, relativeTo: shown) { FileManager.default.fileExists(atPath: $0.path) }
    return linkAction(for: target, shownFile: shown)
  }

  func expectRefused(_ destination: String, sourceLocation: SourceLocation = #_sourceLocation) {
    guard case .refuse = action(destination) else {
      Issue.record("\(destination) should be refused, got \(action(destination))", sourceLocation: sourceLocation)
      return
    }
  }

  @Test func documentsAreOpened() throws {
    try file("report.pdf", "%PDF-1.4\n")
    try file("notes.txt")
    try file("picture.png")
    for name in ["report.pdf", "notes.txt", "picture.png"] {
      #expect(action(name) == .openExternally(folder.appendingPathComponent(name).standardizedFileURL.path), "\(name)")
    }
  }

  @Test func anExecutableWithoutAnExtensionIsRefused() throws {
    try file("run-me", "#!/bin/sh\necho hi\n", executable: true)
    expectRefused("run-me")
  }

  @Test func anyFileWithAnExecuteBitIsRefused() throws {
    try file("notes.txt", executable: true)
    try file("report.pdf", "%PDF-1.4\n", executable: true)
    expectRefused("notes.txt")
    expectRefused("report.pdf")
  }

  @Test func scriptsAreRefusedByTheirTypeAndTheirName() throws {
    for name in ["tool.py", "task.rb", "build.command", "setup.sh", "main.js"] { try file(name) }
    for name in ["tool.py", "task.rb", "build.command", "setup.sh", "main.js"] { expectRefused(name) }
    // `.js` is not in the list of names: its type (a script) refuses it.
    #expect(whyOpeningRuns(fileAt: folder.appendingPathComponent("main.js"))?.contains("of type") == true)
  }

  @Test func locationFilesAreRefused() throws {
    let plist = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>URL</key><string>file:///Applications/Calculator.app</string></dict></plist>\n"
    for name in ["app.fileloc", "site.webloc", "place.inetloc"] { try file(name, plist) }
    for name in ["app.fileloc", "site.webloc", "place.inetloc"] { expectRefused(name) }
    #expect(whyOpeningRuns(fileAt: folder.appendingPathComponent("site.webloc")) != nil)
  }

  @Test func profilesAndPanesAreRefused() throws {
    try file("settings.mobileconfig", "<plist version=\"1.0\"><dict/></plist>\n")
    try bundle("Thing.prefPane")
    try bundle("Script.scptd")
    for name in ["settings.mobileconfig", "Thing.prefPane", "Script.scptd"] { expectRefused(name) }
  }

  /// Installers, archives that unpack themselves into apps, certificates and profiles that install, and Windows and
  /// Java launchers: refused by name, whatever the system makes of them.
  @Test func otherLaunchableFilesAreRefusedByTheirName() throws {
    let names = [
      "Xcode.xip", "App.ipa", "start.jnlp", "page.webarchive", "run.ps1", "run.vbs", "run.cmd", "setup.msi",
      "short.lnk", "app.desktop", "cert.cer", "cert.crt", "id.p12", "id.pfx", "dev.mobileprovision",
      "dev.provisionprofile", "ext.vsix", "ext.xpi", "ext.crx", "flow.alfredworkflow", "Terminal.terminal",
      "setup.command", "tool.tool", "site.webloc", "place.inetloc", "app.fileloc", "x.pkg", "x.dmg",
    ]
    for name in names { try file(name) }
    for name in names { expectRefused(name) }
  }

  /// A `file:` URL is a path like any other: one to an app is refused.
  @Test func aFileURLToAnAppIsRefused() throws {
    let app = try bundle("Calculator.app")
    expectRefused(app.absoluteString)
    expectRefused("file://" + app.path)
  }

  @Test func foldersAndBundlesAreRefused() throws {
    try file("sub/inner.txt")
    try bundle("Calculator.app")
    try bundle("Widget.bundle")
    for name in ["sub", "sub/", "Calculator.app", "Widget.bundle"] { expectRefused(name) }
    // Their own inspection, without the list of names: a folder and an application.
    #expect(whyOpeningRuns(fileAt: folder.appendingPathComponent("sub")) == "a folder")
    let app = whyOpeningRuns(fileAt: folder.appendingPathComponent("Calculator.app"))
    #expect(app != nil)
  }

  @Test func aSymbolicLinkIsJudgedByWhatItPointsAt() throws {
    let app = try bundle("Calculator.app")
    let tool = try file("bin/tool", "#!/bin/sh\n", executable: true)
    let pdf = try file("real.pdf", "%PDF-1.4\n")
    let manager = FileManager.default
    try manager.createSymbolicLink(at: folder.appendingPathComponent("doc.pdf"), withDestinationURL: app)
    try manager.createSymbolicLink(at: folder.appendingPathComponent("paper.pdf"), withDestinationURL: tool)
    try manager.createSymbolicLink(at: folder.appendingPathComponent("link.pdf"), withDestinationURL: pdf)
    expectRefused("doc.pdf")
    expectRefused("paper.pdf")
    #expect(action("link.pdf") == .openExternally(folder.appendingPathComponent("link.pdf").standardizedFileURL.path))
  }
}

@Suite struct LinkClickTests {
  let link = PageLink(characters: NSRange(location: 10, length: 6), destination: "a.md")
  let other = PageLink(characters: NSRange(location: 40, length: 6), destination: "b.md")

  @Test func aReleaseOnTheSameLinkNearThePressIsAClick() {
    let press = LinkPress(link: link, x: 100, y: 200)
    #expect(isLinkClick(press: press, releaseX: 100, releaseY: 200, releasedOn: link, slopPx: 6))
    #expect(isLinkClick(press: press, releaseX: 104, releaseY: 198, releasedOn: link, slopPx: 6))
  }

  @Test func aDragIsNotAClick() {
    let press = LinkPress(link: link, x: 100, y: 200)
    // Moved far, even if the button comes up on the same link.
    #expect(!isLinkClick(press: press, releaseX: 140, releaseY: 200, releasedOn: link, slopPx: 6))
    #expect(!isLinkClick(press: press, releaseX: 100, releaseY: 230, releasedOn: link, slopPx: 6))
  }

  @Test func aReleaseElsewhereOrWithoutAPressIsNotAClick() {
    let press = LinkPress(link: link, x: 100, y: 200)
    #expect(!isLinkClick(press: press, releaseX: 101, releaseY: 200, releasedOn: other, slopPx: 6))
    #expect(!isLinkClick(press: press, releaseX: 101, releaseY: 200, releasedOn: nil, slopPx: 6))
    #expect(!isLinkClick(press: nil, releaseX: 101, releaseY: 200, releasedOn: link, slopPx: 6))
  }
}

/// Which clicks follow which links: only a jump within the page needs no Cmd.
@Suite struct LinkCommandClickTests {
  let shown = URL(fileURLWithPath: "/docs/guide/intro.md")

  func action(_ destination: String) -> LinkAction {
    let existing: Set = ["/docs/guide/other.md", "/docs/guide/intro.md", "/docs/guide/report.pdf"]
    let target = resolveLink(destination, relativeTo: shown) { existing.contains($0.path) }
    return linkAction(for: target, shownFile: shown, inspect: { _ in nil })
  }

  @Test func aPlainClickFollowsOnlyJumpsWithinThePage() {
    for destination in ["#usage", "intro.md#usage", "intro.md"] {
      #expect(clickFollows(action(destination), command: false), "\(destination)")
      #expect(clickFollows(action(destination), command: true), "\(destination)")
    }
  }

  @Test func aPlainClickDoesNotOpenAnExternalLinkButACmdClickDoes() {
    for destination in ["https://example.com", "mailto:a@b.c", "report.pdf"] {
      #expect(action(destination).needsCommand, "\(destination)")
      #expect(!clickFollows(action(destination), command: false), "\(destination)")
      #expect(clickFollows(action(destination), command: true), "\(destination)")
    }
  }

  @Test func anotherMarkdownFileOpensInANewPaneOnlyWithCmd() {
    #expect(action("other.md#part") == .openInNewPane(URL(fileURLWithPath: "/docs/guide/other.md")))
    #expect(!clickFollows(action("other.md"), command: false))
    #expect(clickFollows(action("other.md"), command: true))
  }

  @Test func aRefusedOrEmptyLinkNeedsNoCmd() {
    #expect(!action("gone.md").needsCommand)
    #expect(!action("").needsCommand)
  }

  @Test func aHoveredLinkAddsNothingToTheBar() {
    // The bar's note depends on a copy note, a zoom level and the toggle's hover only.
    #expect(barNote(text: nil, hover: nil) == nil)
    #expect(barNote(text: nil, hover: .path) == nil)
    #expect(barNote(text: "Copied", hover: nil) == .text("Copied"))
  }

  /// The footer's whole text for `destination`, as the viewer builds it, measured one unit per character.
  func footerText(_ destination: String, existing: [String] = [], maxWidth: Double = 1000) -> String {
    let present = Set(existing)
    let target = resolveLink(destination, relativeTo: shown) { present.contains($0.path) }
    let hint = linkAction(for: target, shownFile: shown, inspect: { _ in nil }).needsCommand ? linkCommandHint : nil
    return linkFooterLabel(
      destination: linkStatusText(for: target, destination: destination, home: "/Users/someone"), hint: hint,
      maxWidth: maxWidth, width: { Double($0.count) })
  }

  @Test func theFooterNamesTheDestinationAndTheCmdHintForUrlsFilesAndMarkdownFiles() {
    #expect(footerText("https://example.com/x") == "https://example.com/x  ·  ⌘-click to open")
    #expect(footerText("../a.md#b", existing: ["/docs/a.md"]) == "/docs/a.md#b  ·  ⌘-click to open")
    #expect(footerText("report.pdf", existing: ["/docs/guide/report.pdf"]) == "/docs/guide/report.pdf  ·  ⌘-click to open")
  }

  @Test func theFooterForAHeadingLinkHasNoHint() {
    #expect(footerText("#usage") == "#usage")
    #expect(footerText("intro.md#top", existing: ["/docs/guide/intro.md"]) == "/docs/guide/intro.md#top")
  }

  @Test func aLongDestinationIsShortenedInTheMiddleAndTheHintStays() {
    let text = footerText("https://example.com/a/very/long/path/to/some/page.html#section", maxWidth: 40)
    #expect(text.hasSuffix("  ·  ⌘-click to open"))
    #expect(text.contains("…"))
    #expect(text.hasPrefix("https:"))
    #expect(text.count <= 40)
    // No room for any destination: the hint stands alone.
    #expect(footerText("https://example.com/x", maxWidth: 16) == linkCommandHint)
  }

  @Test func anInjectedOpenerReceivesTheNewPaneFile() {
    final class Recorder: @unchecked Sendable {
      var panes: [URL] = []
    }
    let recorder = Recorder()
    let opener = LinkOpener(open: { _ in }, openInNewPane: { recorder.panes.append($0) })
    if case .openInNewPane(let url) = action("other.md") { opener.openInNewPane(url) }
    #expect(recorder.panes == [URL(fileURLWithPath: "/docs/guide/other.md")])
  }
}
