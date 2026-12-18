import AppKit
import Foundation
import ImageIO

/// Where the vendored Mermaid library, `mermaid.min.js`, is installed.
///
/// It is not compiled into the binary: `scripts/build-app.sh` puts it in the handler app's resources, which the install
/// copies beside `rexmd` and `rexmd setup` into Application Support. A development build finds the repository's copy.
enum MermaidLibrary {
  static let fileName = "mermaid.min.js"
  /// This source file, in the repository the binary was built from.
  private static let thisFile = #filePath

  /// The places looked in, in order: the handler app beside the running executable, the handler app `rexmd setup`
  /// installed, and the repository this file was built from.
  static func candidates(
    executable: URL? = Bundle.main.executableURL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
    sourceFile: String = thisFile
  ) -> [URL] {
    let resources = "rexmd-handler.app/Contents/Resources/" + fileName
    var places: [URL] = []
    if let executable {
      places.append(executable.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(resources))
    }
    places.append(home.appendingPathComponent("Library/Application Support/rexmd/" + resources))
    places.append(
      URL(fileURLWithPath: sourceFile).deletingLastPathComponent().appendingPathComponent("Resources/" + fileName))
    return places
  }

  /// The first readable file among `candidates`, without reading it.
  static func locate(in candidates: [URL] = candidates()) -> URL? {
    candidates.first { FileManager.default.isReadableFile(atPath: $0.path) }
  }

  /// What tells one copy of the library from another without reading it: its size and modification time, which a new
  /// version changes. Nil when `library` cannot be read.
  static func stamp(of library: URL) -> String? {
    guard FileManager.default.isReadableFile(atPath: library.path),
      let attributes = try? FileManager.default.attributesOfItem(atPath: library.path),
      let size = attributes[.size] as? NSNumber, let modified = attributes[.modificationDate] as? Date
    else { return nil }
    return "mermaid \(size.int64Value) \(modified.timeIntervalSince1970)"
  }
}

/// Draws Mermaid diagrams with the vendored library in an offscreen `WKWebView`.
///
/// WebKit is not linked: it is loaded with `dlopen` when the first renderer is made, and the web view is driven through
/// the Objective-C runtime, so a process that shows no diagram never loads it. The library is read, and WebKit loaded,
/// on a background queue; the web view is made on the main thread, never shown, and evaluates the library once.
///
/// Each diagram is rendered to SVG by Mermaid, whose labels are SVG text, then drawn by WebKit itself onto a canvas at
/// the page's scale and handed back as a PNG, so what is drawn is what a browser shows. The PNG is decoded on a
/// background queue. A diagram that takes longer than `timeLimit` fails, and the renderer is spent.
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

  init(library: URL) {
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
    guard hasWebKit, let webView = WebKitRuntime.makeWebView() else { return fail("WebKit could not be loaded") }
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
      "maxSide": Self.maximumSide, "maxPixels": Self.maximumPixels,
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
    let number = jobNumber
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let image = Self.decode(dataURL: png)
      let result = image.map { DiagramResult.image($0, size: CGSize(width: width, height: height)) }
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.decoded(result, number: number) }
      }
    }
  }

  private func decoded(_ result: DiagramResult?, number: Int) {
    guard number == jobNumber, job != nil else { return }
    mark("render")
    complete(result ?? .failed("the drawn diagram could not be decoded"))
  }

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
  nonisolated static func config(_ colors: DiagramColors) -> [String: Any] {
    let background = DiagramColors.css(colors.background), foreground = DiagramColors.css(colors.foreground)
    let muted = DiagramColors.css(colors.muted), accent = DiagramColors.css(colors.accent)
    let surface = DiagramColors.css(colors.surface), border = DiagramColors.css(colors.border)
    let font = "-apple-system, BlinkMacSystemFont, \"Helvetica Neue\", sans-serif"
    return [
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
  /// `maxSide` and `maxPixels`. Returns the PNG as a data URL with the SVG's size, or Mermaid's error message.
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
        const canvas = document.createElement('canvas');
        canvas.width = pixelWidth;
        canvas.height = pixelHeight;
        canvas.getContext('2d').drawImage(image, 0, 0, pixelWidth, pixelHeight);
        return { png: canvas.toDataURL('image/png'), width: width, height: height };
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

/// WebKit, loaded when first needed and driven through the Objective-C runtime, so the binary does not link it.
@MainActor enum WebKitRuntime {
  private nonisolated static let path = "/System/Library/Frameworks/WebKit.framework/WebKit"

  /// Loads WebKit into the process; returns whether it is loaded. Safe from any thread.
  nonisolated static func load() -> Bool {
    dlopen(path, RTLD_NOW) != nil
  }

  /// A new `WKWebView`, never shown, with a data store of its own kept in memory only; `nil` when WebKit is not
  /// loaded. With no persistent data store, WebKit's networking process ends soon after the web view is let go, as its
  /// web content process does, instead of living as long as the viewer.
  static func makeWebView() -> NSObject? {
    guard let type = NSClassFromString("WKWebView") as? NSView.Type,
      let configurationType = NSClassFromString("WKWebViewConfiguration") as? NSObject.Type,
      let storeType = NSClassFromString("WKWebsiteDataStore") as AnyObject?,
      let store = storeType.perform(NSSelectorFromString("nonPersistentDataStore"))?.takeUnretainedValue()
    else { return nil }
    let configuration = configurationType.init()
    configuration.setValue(store, forKey: "websiteDataStore")
    // `-[WKWebView initWithFrame:configuration:]`, called through a protocol that declares it, so the usual
    // alloc/init memory rules apply.
    let maker = unsafeBitCast(type as AnyClass, to: WebViewMaking.Type.self)
    return maker.init(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration) as? NSObject
  }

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
