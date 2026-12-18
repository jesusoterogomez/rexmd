import AppKit
import Darwin
import Foundation
@testable import RexmdLayout
import Testing

/// A server on a free local port that only counts the connections made to it: any request from the web view, for any
/// path, is one.
private final class ConnectionCounter: @unchecked Sendable {
  let port: UInt16
  private let socket: Int32
  private let source: DispatchSourceRead
  private let lock = NSLock()
  private var connections = 0

  init() throws {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bound == 0, listen(fd, 16) == 0 else {
      close(fd)
      throw POSIXError(.EIO)
    }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    socket = fd
    port = UInt16(bigEndian: address.sin_port)
    source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
    source.setEventHandler { [self] in
      let client = accept(fd, nil, nil)
      guard client >= 0 else { return }
      lock.withLock { connections += 1 }
      close(client)
    }
    source.resume()
  }

  var count: Int { lock.withLock { connections } }

  /// `http://127.0.0.1:PORT/` and `path`.
  func url(_ path: String) -> String { "http://127.0.0.1:\(port)/\(path)" }

  deinit {
    source.cancel()
    close(socket)
  }
}

/// Waits `seconds` on the main queue's clock.
@MainActor private func pause(_ seconds: Double) async {
  await OnceWaiter.wait { resume in DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { resume() } }
}

/// The web view Mermaid draws in, made as the renderer makes it.
@MainActor private func lockedWebView() async -> NSObject? {
  #expect(WebKitRuntime.load())
  var made: NSObject?
  await OnceWaiter.wait { resume in
    WebKitRuntime.makeWebView { webView, error in
      if let error { Issue.record("no web view: \(error)") }
      made = webView
      resume()
    }
  }
  return made
}

/// Runs `body` in `webView` as the renderer runs its script, with `arguments`; its value, or nil after recording the
/// error.
@MainActor private func run(_ body: String, _ arguments: [String: Any] = [:], in webView: NSObject) async -> Any? {
  var result: Any?
  await OnceWaiter.wait { resume in
    WebKitRuntime.callAsync(body, arguments: arguments, in: webView) { value, error in
      if let error { Issue.record("script failed: \(error)") }
      result = value
      resume()
    }
  }
  return result
}

/// What the Mermaid web view lets a document do. A document is untrusted input: its diagrams may ask for remote
/// images, links and looser settings, and none of it may reach the network or run script.
@MainActor @Suite(
  .enabled(if: CGSessionCopyCurrentDictionary() != nil, "needs a window server"), .timeLimit(.minutes(1)), .serialized)
struct MermaidLockdownTests {
  /// The repository's copy, the one the release ships, so the tests need no installed rexmd.
  let library: URL? = vendoredMermaid

  /// Every way a page can reach for a URL, tried directly in the web view: none gets through.
  @Test func theWebViewMakesNoRequestAtAll() async throws {
    let server = try ConnectionCounter()
    let webView = try #require(await lockedWebView())
    _ = await run(
      """
      fetch(base + 'fetch').catch(() => {});
      const xhr = new XMLHttpRequest(); xhr.open('GET', base + 'xhr'); xhr.send();
      const image = new Image(); image.src = base + 'image'; document.body.appendChild(image);
      const frame = document.createElement('iframe'); frame.src = base + 'frame'; document.body.appendChild(frame);
      const style = document.createElement('link'); style.rel = 'stylesheet'; style.href = base + 'style';
      document.head.appendChild(style);
      try { new WebSocket('ws://127.0.0.1:' + port + '/socket'); } catch (error) {}
      navigator.sendBeacon && navigator.sendBeacon(base + 'beacon', 'x');
      window.open(base + 'window');
      location.href = base + 'navigation';
      return 0;
      """, ["base": server.url(""), "port": Int(server.port)], in: webView)
    await pause(1.5)
    #expect(server.count == 0)
  }

  /// The blank page the web view starts on is the only one it ever shows: its navigation delegate refuses the rest,
  /// whatever the scheme.
  @Test func everyNavigationIsRefused() async throws {
    let webView = try #require(await lockedWebView())
    let delegate = try #require(webView.value(forKey: "navigationDelegate") as? NSObject)
    let selector = NSSelectorFromString("webView:decidePolicyForNavigationAction:decisionHandler:")
    #expect(delegate.responds(to: selector))
    _ = await run("location.href = 'data:text/html,<p>away</p>'; return 0;", in: webView)
    await pause(0.5)
    #expect(await run("return location.href", in: webView) as? String == "about:blank")
  }

  /// Markup from a diagram runs no script: an inline handler on an element Mermaid could put in the page does nothing.
  @Test func markupRunsNoScript() async throws {
    let webView = try #require(await lockedWebView())
    let ran = await run(
      """
      window.ran = false;
      document.body.innerHTML = '<img src="x" onerror="window.ran = true"><svg onload="window.ran = true"></svg>';
      await new Promise(done => setTimeout(done, 300));
      return window.ran === true;
      """, in: webView)
    #expect(ran as? Bool == false)
  }

  /// Mermaid is set to its strictest level, `stricter`, and a document cannot loosen it with an `init` directive or
  /// front matter: links and remote images are dropped from the SVG.
  @Test func aDocumentCannotLoosenMermaid() async throws {
    let library = try #require(library)
    let webView = try #require(await lockedWebView())
    let script = try String(contentsOf: library, encoding: .utf8)
    await OnceWaiter.wait { resume in
      WebKitRuntime.evaluate(script + "\n;0", in: webView) { error in
        if let error { Issue.record("library: \(error)") }
        resume()
      }
    }
    #expect(WebDiagramRenderer.config(DiagramColors(.fallbackDark))["securityLevel"] as? String == "stricter")
    let sources = [
      "%%{init: {\"securityLevel\": \"loose\"}}%%\nflowchart LR\n  A --> B\n  click A href \"https://example.com/click\"",
      "---\nconfig:\n  securityLevel: loose\n---\nflowchart LR\n  A --> B\n  click B \"https://example.com/front\"",
      "flowchart LR\n  A@{ img: \"https://example.com/image.png\", label: \"pic\", pos: \"t\", w: 60, h: 60 }",
      "%%{init: {\"securityLevel\": \"loose\", \"imageLabels\": true, \"linkSchemes\": [\"https\", \"javascript\"]}}%%\n"
        + "flowchart LR\n  A[\"<img src='https://example.com/label.png'>\"] --> B\n  click B \"javascript:alert(1)\"",
    ]
    for (index, source) in sources.enumerated() {
      let svg = await run(
        """
        mermaid.initialize(config);
        try { return (await mermaid.render(id, source)).svg; } catch (error) { return 'error: ' + String(error); }
        """,
        ["config": WebDiagramRenderer.config(DiagramColors(.fallbackDark)), "id": "lock-\(index)", "source": source],
        in: webView) as? String
      let drawn = try #require(svg)
      #expect(drawn.hasPrefix("<svg"), "\(source)\n\(drawn.prefix(400))")
      // A label's text may say anything; no attribute may point anywhere, and no element may be HTML.
      let pointing = drawn.matches(of: /<[^<>]*\b(href|src)\s*=\s*["'][^"']*(example\.com|javascript:)/.ignoresCase())
      #expect(pointing.isEmpty, "\(source)\n\(pointing.map { String($0.output.0) })")
      #expect(!drawn.contains("<img") && !drawn.contains("<foreignObject"), "\(source)")
    }
  }

  /// Hostile diagrams drawn by the renderer, end to end: remote images, links and directives that try to loosen
  /// Mermaid make no request, and a source that tries to break out of its string runs nothing.
  @Test func hostileDiagramsMakeNoRequest() async throws {
    let library = try #require(library)
    let server = try ConnectionCounter()
    let renderer = WebDiagramRenderer(library: library)
    let sources = [
      "flowchart LR\n  A@{ img: \"\(server.url("node.png"))\", label: \"pic\", pos: \"t\", w: 60, h: 60 }",
      "%%{init: {\"securityLevel\": \"loose\", \"imageLabels\": true}}%%\n"
        + "flowchart LR\n  A[\"<img src='\(server.url("label.png"))'>\"] --> B",
      "flowchart LR\n  A --> B\n  click A href \"\(server.url("click"))\"\n  click B \"\(server.url("callback"))\"",
      "---\nconfig:\n  securityLevel: loose\n---\nflowchart LR\n  A[\"x\"] --> B\n  click A \"\(server.url("front"))\"",
      "flowchart LR\n  A[\"');</script><script>fetch('\(server.url("splice"))')</script>\"] --> B",
    ]
    for source in sources {
      await OnceWaiter.wait { resume in
        renderer.render(source: source, colors: DiagramColors(.fallbackDark), scale: 2) { _ in resume() }
      }
    }
    await pause(1)
    #expect(server.count == 0)
    #expect(renderer.isUsable)
  }

  /// The navigation delegate's decisions: one blank load while it is expected, nothing else, ever.
  @Test func theNavigationGuardLetsOnlyTheFirstBlankLoadThrough() {
    final class Frame: NSObject {
      @objc var mainFrame: Bool
      init(main: Bool) { mainFrame = main }
    }
    final class Action: NSObject {
      @objc var request: NSURLRequest
      @objc var targetFrame: Frame?
      init(_ url: String, main: Bool = true) {
        request = NSURLRequest(url: URL(string: url)!)
        targetFrame = Frame(main: main)
      }
    }
    let navigation = NavigationGuard()
    let webView = NSObject()
    func decision(_ url: String, main: Bool = true) -> Int {
      var policy = -1
      navigation.decide(webView, action: Action(url, main: main)) { policy = $0 }
      return policy
    }
    // Before the load is started, and for anything but the blank page while it loads: cancelled (0).
    #expect(decision("about:blank") == 0)
    var loaded: [String?] = []
    navigation.expectBlankLoad { loaded.append($0) }
    for url in ["https://example.com", "http://127.0.0.1/", "file:///etc/hosts", "data:text/html,x", "javascript:1"] {
      #expect(decision(url) == 0, "\(url)")
    }
    #expect(decision("about:blank", main: false) == 0)
    // The blank page in the main frame, while expected: allowed (1).
    #expect(decision("about:blank") == 1)
    navigation.finished(webView, navigation: nil)
    #expect(loaded.count == 1 && loaded[0] == nil)
    // Once loaded, the blank page too is refused.
    #expect(decision("about:blank") == 0)
  }

  /// Images: a remote source is never read, and a local SVG that refers to remote images, styles and fonts is drawn
  /// without asking for them.
  @Test func imagesMakeNoRequest() async throws {
    let server = try ConnectionCounter()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-svg-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let svg = """
      <?xml-stylesheet href="\(server.url("sheet.css"))"?>
      <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="40" height="40">
        <style>@import url("\(server.url("import.css"))"); @font-face { font-family: x; src: url("\(server.url("font"))"); }
          text { font-family: x; }</style>
        <rect width="40" height="40" fill="url(\(server.url("fill#p")))"/>
        <image href="\(server.url("image.png"))" width="40" height="40"/>
        <image xlink:href="\(server.url("old.png"))" width="40" height="40"/>
        <use href="\(server.url("sprite.svg#a"))"/>
        <text y="20">x</text>
      </svg>
      """
    try svg.write(to: folder.appendingPathComponent("remote.svg"), atomically: true, encoding: .utf8)
    let images = FileImageProvider(baseDirectory: folder)
    #expect(images.image(source: "remote.svg") != nil)
    #expect(images.image(source: server.url("direct.png")) == nil)
    await pause(1)
    #expect(server.count == 0)
  }

  /// The counter itself counts: a plain request from this process reaches it.
  @Test func theCounterSeesARequest() async throws {
    let server = try ConnectionCounter()
    let url = try #require(URL(string: server.url("probe")))
    _ = try? await URLSession.shared.data(from: url)
    #expect(server.count >= 1)
  }
}
