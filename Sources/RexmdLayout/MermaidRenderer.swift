import AppKit
import Foundation
import ImageIO

/// Draws Mermaid diagrams with the vendored library in an offscreen `WKWebView`.
///
/// WebKit is not linked: it is loaded with `dlopen` when the first renderer is made, and the web view is driven through
/// the Objective-C runtime, so a process that shows no diagram never loads it. The library is read, and WebKit loaded,
/// on a background queue; the web view is made on the main thread, never shown, and evaluates the library once.
///
/// Each diagram is rendered to SVG by Mermaid, whose labels are SVG text, then drawn by WebKit itself onto a canvas at
/// the page's scale and handed back as a PNG, so what is drawn is what a browser shows. When WebKit cannot give that
/// canvas a GPU buffer, the diagram is drawn again on a canvas kept in memory. The PNG is decoded on a background queue. A diagram that takes longer than `timeLimit` fails, and the renderer is spent.
///
/// The document is untrusted. The web view loads nothing from anywhere and runs no script but rexmd's
/// (`WebKitRuntime.makeWebView(completion:)`); Mermaid runs at its strictest level (`config(_:)`); and a diagram's
/// source and configuration reach the drawing script as arguments, never as script text.
@MainActor final class WebDiagramRenderer: DiagramRendering {
  /// The longest a render may take.
  static let timeLimit: TimeInterval = 15
  /// The longest side and the most pixels a diagram is drawn at.
  nonisolated static let maximumSide = 10_000.0
  nonisolated static let maximumPixels = 16_000_000.0

  /// Everything besides the source, the scale and the library that decides how a diagram in `colors` is drawn: the
  /// drawing script, its limits and Mermaid's configuration. Part of the disk cache's key, so a change to any of them
  /// draws diagrams again.
  nonisolated static func drawingDescription(_ colors: DiagramColors) -> String {
    let configuration =
      (try? JSONSerialization.data(withJSONObject: config(colors), options: [.sortedKeys]))
      .map { String(decoding: $0, as: UTF8.self) } ?? ""
    return "\(drawScript)\n\(maximumSide) \(maximumPixels)\n\(configuration)"
  }

  private struct Job {
    var source: String
    var colors: DiagramColors
    var scale: CGFloat
    var completion: @MainActor (DiagramResult) -> Void
  }

  private enum Stage {
    case loading
    case ready
    case broken(String)
  }

  private var stage = Stage.loading
  private var webView: NSObject?
  /// The job waiting for the library to load, or being drawn.
  private var job: Job?
  private var jobNumber = 0
  private(set) var isUsable = true

  /// When the process's first renderer reached each step of its start, in seconds since 1970: `begin`, `read` (library
  /// read and WebKit loaded), `webView`, `script` (library evaluated) and `render` (first diagram drawn and decoded).
  /// For `--debug-state`.
  private(set) static var coldStart: [String: Double] = [:]
  /// Whether this renderer is the process's first, whose start `coldStart` records.
  private let recordsStart: Bool

  /// Whether diagrams go straight to the canvas kept in memory, as they do when the GPU canvas fails; for tests.
  private let drawsInMemory: Bool

  init(library: URL, drawsInMemory: Bool = false) {
    self.drawsInMemory = drawsInMemory
    recordsStart = Self.coldStart.isEmpty
    if recordsStart { Self.coldStart["begin"] = Date().timeIntervalSince1970 }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let script = try? String(contentsOf: library, encoding: .utf8)
      let hasWebKit = WebKitRuntime.load()
      let read = Date().timeIntervalSince1970
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self?.mark("read", at: read)
          self?.start(script: script, hasWebKit: hasWebKit)
        }
      }
    }
  }

  private func mark(_ step: String, at time: Double = Date().timeIntervalSince1970) {
    guard recordsStart, Self.coldStart[step] == nil else { return }
    Self.coldStart[step] = time
  }

  func render(
    source: String, colors: DiagramColors, scale: CGFloat, completion: @escaping @MainActor (DiagramResult) -> Void
  ) {
    job = Job(source: source, colors: colors, scale: scale, completion: completion)
    switch stage {
    case .loading: break
    case .ready: drawJob()
    case .broken(let message): complete(.failed(message))
    }
  }

  // MARK: Starting

  private func start(script: String?, hasWebKit: Bool) {
    guard let script else { return fail("the Mermaid library could not be read") }
    guard hasWebKit else { return fail("WebKit could not be loaded") }
    WebKitRuntime.makeWebView { [weak self] webView, error in
      guard let self else { return }
      guard let webView else { return fail(error ?? "WebKit could not be loaded") }
      evaluate(script, in: webView)
    }
  }

  private func evaluate(_ script: String, in webView: NSObject) {
    self.webView = webView
    mark("webView")
    // `;0`: the script's own value would be its last statement's, which need not be one WebKit can hand back.
    WebKitRuntime.evaluate(script + "\n;0", in: webView) { [weak self] error in
      guard let self else { return }
      if let error {
        fail("the Mermaid library could not be loaded: " + error)
      } else {
        mark("script")
        stage = .ready
        if job != nil { drawJob() }
      }
    }
  }

  private func fail(_ message: String) {
    stage = .broken(message)
    webView = nil
    isUsable = false
    if job != nil { complete(.failed(message)) }
  }

  // MARK: Drawing

  private func drawJob() {
    guard let job, let webView else { return }
    jobNumber += 1
    let number = jobNumber
    let arguments: [String: Any] = [
      "id": "rexmd-diagram-\(number)", "source": job.source, "config": Self.config(job.colors), "scale": Double(job.scale),
      "maxSide": Self.maximumSide, "maxPixels": Self.maximumPixels, "inMemoryFirst": drawsInMemory,
    ]
    WebKitRuntime.callAsync(Self.drawScript, arguments: arguments, in: webView) { [weak self] value, error in
      guard let self, number == jobNumber, self.job != nil else { return }
      if let error {
        // The web content process is gone, or WebKit refused the call: start again for the next diagram.
        isUsable = false
        return complete(.failed(error))
      }
      receive(value as? [String: Any] ?? [:])
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeLimit) { [weak self] in
      MainActor.assumeIsolated { self?.timeOut(number) }
    }
  }

  /// Decodes the PNG the script returned off the main thread.
  private func receive(_ value: [String: Any]) {
    if let message = value["error"] as? String { return complete(.failed(message)) }
    guard let png = value["png"] as? String, let width = value["width"] as? Double, let height = value["height"] as? Double
    else { return complete(.failed("the diagram could not be drawn")) }
    if let first = value["inMemory"] as? String, Self.inMemoryCanvasCause == nil { Self.inMemoryCanvasCause = first }
    let number = jobNumber
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let image = Self.decode(dataURL: png)
      let result: DiagramResult =
        image.map { .image($0, size: CGSize(width: width, height: height)) }
        ?? .failed("the drawn diagram could not be decoded (\(png.count) characters: \(png.prefix(40)))")
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.decoded(result, number: number) }
      }
    }
  }

  private func decoded(_ result: DiagramResult, number: Int) {
    guard number == jobNumber, job != nil else { return }
    mark("render")
    complete(result)
  }

  /// What the GPU canvas gave the first time a diagram had to be drawn on a canvas kept in memory instead, for tests
  /// and diagnostics; nil while every diagram has been drawn on the GPU canvas.
  private(set) static var inMemoryCanvasCause: String?

  /// Fails job `number` if it is still being drawn, and spends the renderer: its page may be stuck.
  private func timeOut(_ number: Int) {
    guard number == jobNumber, job != nil else { return }
    isUsable = false
    complete(.failed("the diagram took too long to draw"))
  }

  private func complete(_ result: DiagramResult) {
    guard let job else { return }
    self.job = nil
    job.completion(result)
  }

  /// The decoded image in a `data:image/png;base64,` URL.
  private nonisolated static func decode(dataURL: String) -> CGImage? {
    guard let comma = dataURL.firstIndex(of: ","),
      let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
      let source = CGImageSourceCreateWithData(data as CFData, nil)
    else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
  }

  /// Mermaid's configuration for `colors`: the `base` theme, whose variables are all derived from a few, set from the
  /// page's theme. Nodes are filled with the code-box surface and outlined in the accent; lines are `muted`; text is
  /// the foreground. The background stays transparent, so the page shows through.
  ///
  /// The document is untrusted, so Mermaid runs at its strictest level, `stricter`: links and images keep only
  /// relative and `data:` URLs, and HTML in labels stays text (`imageLabels` off). Mermaid 13 keeps `securityLevel`,
  /// `imageLabels`, `linkSchemes` and its other `secure` keys out of reach of a diagram's `%%{init}%%` directive and
  /// front matter, which can still change its theme.
  nonisolated static func config(_ colors: DiagramColors) -> [String: Any] {
    let background = DiagramColors.css(colors.background), foreground = DiagramColors.css(colors.foreground)
    let muted = DiagramColors.css(colors.muted), accent = DiagramColors.css(colors.accent)
    let surface = DiagramColors.css(colors.surface), border = DiagramColors.css(colors.border)
    let font = "-apple-system, BlinkMacSystemFont, \"Helvetica Neue\", sans-serif"
    return [
      "securityLevel": "stricter",
      "imageLabels": false,
      "startOnLoad": false,
      "theme": "base",
      "fontFamily": font,
      "themeVariables": [
        "darkMode": colors.isDark,
        "fontFamily": font,
        "background": background,
        "primaryColor": surface,
        "primaryTextColor": foreground,
        "primaryBorderColor": accent,
        "secondaryColor": surface,
        "secondaryTextColor": foreground,
        "secondaryBorderColor": muted,
        "tertiaryColor": background,
        "tertiaryTextColor": foreground,
        "tertiaryBorderColor": border,
        "mainBkg": surface,
        "nodeBorder": accent,
        "lineColor": muted,
        "textColor": foreground,
        "titleColor": foreground,
        "clusterBkg": background,
        "clusterBorder": border,
        "edgeLabelBackground": background,
        "noteBkgColor": surface,
        "noteTextColor": foreground,
        "noteBorderColor": border,
        "actorBkg": surface,
        "actorBorder": accent,
        "actorTextColor": foreground,
        "actorLineColor": muted,
        "signalColor": foreground,
        "signalTextColor": foreground,
        "labelBoxBkgColor": surface,
        "labelBoxBorderColor": border,
        "labelTextColor": foreground,
        "loopTextColor": foreground,
      ] as [String: Any],
    ]
  }

  /// Renders `source` with Mermaid, then draws the SVG onto a canvas `scale` times its size in pixels, within
  /// `maxSide` and `maxPixels`. Returns the PNG as a data URL with the SVG's size, or Mermaid's error message. A canvas
  /// whose PNG comes back empty is drawn again with `willReadFrequently`, which WebKit keeps in memory rather than on
  /// the GPU; `inMemory` then says what the first canvas gave.
  nonisolated static let drawScript = """
    try {
      mermaid.initialize(config);
      const out = await mermaid.render(id, source);
      const svg = new DOMParser().parseFromString(out.svg, 'image/svg+xml').documentElement;
      const box = svg.viewBox && svg.viewBox.baseVal;
      const width = box && box.width > 0 ? box.width : out.width;
      const height = box && box.height > 0 ? box.height : out.height;
      if (!(width > 0 && height > 0)) return { error: 'the diagram is empty' };
      const fit = Math.min(1, maxSide / (width * scale), maxSide / (height * scale),
        Math.sqrt(maxPixels / (width * height * scale * scale)));
      const pixelWidth = Math.max(1, Math.round(width * scale * fit));
      const pixelHeight = Math.max(1, Math.round(height * scale * fit));
      svg.setAttribute('width', String(width));
      svg.setAttribute('height', String(height));
      const blob = new Blob([new XMLSerializer().serializeToString(svg)], { type: 'image/svg+xml' });
      const url = URL.createObjectURL(blob);
      try {
        const image = new Image();
        await new Promise((loaded, failed) => {
          image.onload = loaded;
          image.onerror = () => failed(new Error('the drawn diagram could not be loaded'));
          image.src = url;
        });
        const draw = (settings) => {
          const canvas = document.createElement('canvas');
          canvas.width = pixelWidth;
          canvas.height = pixelHeight;
          const context = canvas.getContext('2d', settings);
          if (!context) return 'no 2D context';
          context.drawImage(image, 0, 0, pixelWidth, pixelHeight);
          return canvas.toDataURL('image/png');
        };
        const isPNG = (url) => url.startsWith('data:image/png;base64,') && url.length > 22;
        const png = draw(inMemoryFirst ? { willReadFrequently: true } : undefined);
        if (isPNG(png)) return { png: png, width: width, height: height };
        // WebKit could not make or read back the canvas's GPU buffer, and gave an empty "data:," URL. A canvas that is
        // read often is kept in memory and drawn without the GPU: draw on one of those instead.
        const again = draw({ willReadFrequently: true });
        if (isPNG(again)) return { png: again, width: width, height: height, inMemory: png.slice(0, 32) };
        return { error: 'the diagram could not be drawn on a ' + pixelWidth + ' by ' + pixelHeight + ' px canvas ('
          + JSON.stringify(png.slice(0, 32)) + ', then in memory ' + JSON.stringify(again.slice(0, 32)) + ')' };
      } finally {
        URL.revokeObjectURL(url);
      }
    } catch (error) {
      return { error: String((error && error.message) || error) };
    }
    """
}

/// `WKWebView`'s initializer with a configuration, which the runtime cannot reach through `NSView`.
@objc private protocol WebViewMaking: AnyObject {
  init(frame: CGRect, configuration: NSObject)
}

/// A web view's navigation delegate: it lets through one load of a blank page, the one `WebKitRuntime` starts, and
/// cancels every other navigation and response, so that blank page is the only one the web view ever shows. WebKit
/// asks a delegate only for the methods it responds to, and calls them on the main thread.
final class NavigationGuard: NSObject {
  /// `WKNavigationActionPolicyCancel` / `WKNavigationResponsePolicyCancel`, and `...Allow`.
  private static let cancel = 0, allow = 1
  /// Called once the blank page has loaded (nil) or could not (the error's description); nil once it has been.
  private var blankLoaded: ((String?) -> Void)?

  /// Lets one load of `about:blank` through, then calls `completion` with how it ended.
  func expectBlankLoad(_ completion: @escaping (String?) -> Void) {
    blankLoaded = completion
  }

  @objc(webView:decidePolicyForNavigationAction:decisionHandler:)
  func decide(_ webView: NSObject, action: NSObject, handler: @escaping @convention(block) (Int) -> Void) {
    let url = action.value(forKeyPath: "request.URL.absoluteString") as? String
    let isFrame = (action.value(forKeyPath: "targetFrame.mainFrame") as? Bool) == true
    handler(blankLoaded != nil && isFrame && url == "about:blank" ? Self.allow : Self.cancel)
  }

  @objc(webView:decidePolicyForNavigationResponse:decisionHandler:)
  func decide(_ webView: NSObject, response: NSObject, handler: @escaping @convention(block) (Int) -> Void) {
    let url = response.value(forKeyPath: "response.URL.absoluteString") as? String
    handler(blankLoaded != nil && url == "about:blank" ? Self.allow : Self.cancel)
  }

  @objc(webView:didFinishNavigation:)
  func finished(_ webView: NSObject, navigation: NSObject?) {
    end(nil)
  }

  @objc(webView:didFailNavigation:withError:)
  func failed(_ webView: NSObject, navigation: NSObject?, error: NSError) {
    end(error.localizedDescription)
  }

  @objc(webView:didFailProvisionalNavigation:withError:)
  func failedEarly(_ webView: NSObject, navigation: NSObject?, error: NSError) {
    end(error.localizedDescription)
  }

  private func end(_ error: String?) {
    let completion = blankLoaded
    blankLoaded = nil
    completion?(error)
  }
}

/// WebKit, loaded when first needed and driven through the Objective-C runtime, so the binary does not link it.
@MainActor enum WebKitRuntime {
  private nonisolated static let path = "/System/Library/Frameworks/WebKit.framework/WebKit"

  /// Loads WebKit into the process; returns whether it is loaded. Safe from any thread.
  nonisolated static func load() -> Bool {
    dlopen(path, RTLD_NOW) != nil
  }

  /// The content rules every web view gets: every load is blocked, whatever its scheme (`http`, `https`, `file`,
  /// `ws`, ...), except `data:` and `blob:` URLs, which stay in the page. The drawing script loads the SVG from a
  /// `blob:` URL; nothing a diagram says can reach the network.
  nonisolated static let contentRules = """
    [
      {"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
      {"trigger": {"url-filter": "^blob:"}, "action": {"type": "ignore-previous-rules"}}
    ]
    """
  private static let rulesIdentifier = "rexmd-no-network"
  /// `contentRules` compiled, once per process.
  private static var compiledRules: NSObject?
  /// The key a web view keeps its `NavigationGuard` under: the web view holds its delegate weakly.
  nonisolated(unsafe) private static var guardKey: UInt8 = 0

  /// A new web view, locked down: no loads but `data:` and `blob:` URLs (`contentRules`), no navigation away from the
  /// blank page it loads first, and no script from web content (inline handlers, `<script>` elements, `javascript:`
  /// URLs), only what rexmd evaluates. That blank page is loaded so the page's preferences, which turn web content's
  /// script off, apply. `completion` gets the web view once the page has loaded, on the main thread, or why it could
  /// not be made. It is never made without its rules.
  static func makeWebView(completion: @escaping @MainActor (NSObject?, String?) -> Void) {
    withRules { rules, error in
      guard let rules else { return completion(nil, error ?? "the content rules could not be compiled") }
      guard let webView = makeWebView(rules: rules) else { return completion(nil, "WebKit could not be loaded") }
      let navigation = NavigationGuard()
      objc_setAssociatedObject(webView, &guardKey, navigation, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
      webView.setValue(navigation, forKey: "navigationDelegate")
      navigation.expectBlankLoad { error in
        MainActor.assumeIsolated {
          completion(error == nil ? webView : nil, error.map { "the blank page could not be loaded: " + $0 })
        }
      }
      let load = NSSelectorFromString("loadHTMLString:baseURL:")
      guard webView.responds(to: load) else { return completion(nil, "WebKit has no loadHTMLString") }
      _ = webView.perform(load, with: "<!doctype html><html><head></head><body></body></html>", with: nil)
    }
  }

  /// Calls `completion` with `contentRules` compiled, compiling them the first time.
  private static func withRules(_ completion: @escaping @MainActor (NSObject?, String?) -> Void) {
    if let compiledRules { return completion(compiledRules, nil) }
    let selector = NSSelectorFromString("compileContentRuleListForIdentifier:encodedContentRuleList:completionHandler:")
    guard let storeType = NSClassFromString("WKContentRuleListStore") as AnyObject?,
      let store = storeType.perform(NSSelectorFromString("defaultStore"))?.takeUnretainedValue() as? NSObject,
      store.responds(to: selector)
    else { return completion(nil, "WebKit has no content rules") }
    let function = unsafeBitCast(store.method(for: selector), to: Compile.self)
    let handler: Completion = { list, error in
      MainActor.assumeIsolated {
        if let list = list as? NSObject, compiledRules == nil { compiledRules = list }
        completion(compiledRules, error.map(message))
      }
    }
    function(store, selector, rulesIdentifier as NSString, contentRules as NSString, handler)
  }

  /// A new `WKWebView` with `rules`, never shown, with a data store of its own kept in memory only. With no persistent
  /// data store, WebKit's networking process ends soon after the web view is let go, as its web content process does,
  /// instead of living as long as the viewer.
  private static func makeWebView(rules: NSObject) -> NSObject? {
    guard let type = NSClassFromString("WKWebView") as? NSView.Type,
      let configurationType = NSClassFromString("WKWebViewConfiguration") as? NSObject.Type,
      let storeType = NSClassFromString("WKWebsiteDataStore") as AnyObject?,
      let store = storeType.perform(NSSelectorFromString("nonPersistentDataStore"))?.takeUnretainedValue()
    else { return nil }
    let configuration = configurationType.init()
    configuration.setValue(store, forKey: "websiteDataStore")
    guard let content = configuration.value(forKey: "userContentController") as? NSObject,
      let pages = configuration.value(forKey: "defaultWebpagePreferences") as? NSObject,
      let preferences = configuration.value(forKey: "preferences") as? NSObject
    else { return nil }
    _ = content.perform(NSSelectorFromString("addContentRuleList:"), with: rules)
    pages.setValue(false, forKey: "allowsContentJavaScript")
    preferences.setValue(false, forKey: "javaScriptCanOpenWindowsAutomatically")
    // `-[WKWebView initWithFrame:configuration:]`, called through a protocol that declares it, so the usual
    // alloc/init memory rules apply.
    let maker = unsafeBitCast(type as AnyClass, to: WebViewMaking.Type.self)
    return maker.init(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration) as? NSObject
  }

  private typealias Compile = @convention(c) (AnyObject, Selector, NSString, NSString, Completion?) -> Void
  private typealias Completion = @convention(block) (AnyObject?, NSError?) -> Void
  private typealias Evaluate = @convention(c) (AnyObject, Selector, NSString, Completion?) -> Void
  private typealias CallAsync =
    @convention(c) (AnyObject, Selector, NSString, NSDictionary?, AnyObject?, AnyObject, Completion?) -> Void

  /// `evaluateJavaScript:completionHandler:`; `completion` gets the error's message, or `nil` on success.
  static func evaluate(_ script: String, in webView: NSObject, completion: @escaping @MainActor (String?) -> Void) {
    let selector = NSSelectorFromString("evaluateJavaScript:completionHandler:")
    guard webView.responds(to: selector) else { return completion("WebKit has no evaluateJavaScript") }
    let function = unsafeBitCast(webView.method(for: selector), to: Evaluate.self)
    let handler: Completion = { _, error in
      MainActor.assumeIsolated { completion(error.map(message)) }
    }
    function(webView, selector, script as NSString, handler)
  }

  /// `callAsyncJavaScript:arguments:inFrame:inContentWorld:completionHandler:` in the page's world, which awaits the
  /// promise `body` returns; `completion` gets its value, or the error's message.
  static func callAsync(
    _ body: String, arguments: [String: Any], in webView: NSObject,
    completion: @escaping @MainActor (Any?, String?) -> Void
  ) {
    let selector = NSSelectorFromString("callAsyncJavaScript:arguments:inFrame:inContentWorld:completionHandler:")
    guard webView.responds(to: selector),
      let worldType = NSClassFromString("WKContentWorld") as AnyObject?,
      let world = worldType.perform(NSSelectorFromString("pageWorld"))?.takeUnretainedValue()
    else { return completion(nil, "WebKit has no callAsyncJavaScript") }
    let function = unsafeBitCast(webView.method(for: selector), to: CallAsync.self)
    let handler: Completion = { value, error in
      MainActor.assumeIsolated { completion(value, error.map(message)) }
    }
    function(webView, selector, body as NSString, arguments as NSDictionary, nil, world, handler)
  }

  /// A WebKit error's message: the JavaScript exception's when there is one.
  private static func message(_ error: NSError) -> String {
    (error.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? error.localizedDescription
  }
}
