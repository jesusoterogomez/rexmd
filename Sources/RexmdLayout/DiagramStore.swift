import CoreGraphics
import Foundation

/// Draws Mermaid diagrams, one at a time.
@MainActor protocol DiagramRendering: AnyObject {
  /// Draws `source` in `colors` at `scale` device pixels per point, and calls `completion` on the main actor once with
  /// the result. Called only after the previous render has completed.
  func render(
    source: String, colors: DiagramColors, scale: CGFloat, completion: @escaping @MainActor (DiagramResult) -> Void)
  /// False once the renderer cannot draw again, as after a render that ran too long; the store then makes a new one.
  var isUsable: Bool { get }
}

/// Rendered Mermaid diagrams, by source text, theme colours and scale, and the renderer that draws them.
///
/// The renderer, and with it the Mermaid library and the web view that runs it, is made only when the first diagram
/// is asked for, so a document without one costs nothing here. It draws one diagram at a time, in the order asked,
/// skipping a request whose pages are all gone, and is let go `idleRelease` after the last one finishes, or at once by
/// `releaseRenderer()`. When the library is not installed every request completes as `.unavailable`.
///
/// Results are kept, the least recently used dropped first, while their bitmaps fit in `cacheBytes`; errors are kept
/// too, so a reload does not draw a broken diagram again.
@MainActor public final class DiagramStore {
  /// The bitmap bytes kept; the newest result is kept even when it alone is larger.
  static let cacheBytes = 128 * 1024 * 1024
  /// How long the renderer is kept with nothing to draw.
  static let idleRelease: TimeInterval = 180

  private struct Waiter {
    weak var owner: HighlightOwner?
    let hasOwner: Bool
    let onReady: @MainActor () -> Void

    var isAlive: Bool { !hasOwner || owner != nil }
  }

  private let makeRenderer: @MainActor () -> (any DiagramRendering)?
  private let idleRelease: TimeInterval
  private var renderer: (any DiagramRendering)?
  /// Set once the renderer could not be made because the library is not installed.
  private var isUnavailable = false
  private var cache: [DiagramKey: (result: DiagramResult, lastUse: UInt64)] = [:]
  private var cachedBytes = 0
  private var clock: UInt64 = 0
  private var waiting: [DiagramKey: [Waiter]] = [:]
  /// Keys to draw, oldest first.
  private var queued: [DiagramKey] = []
  private var isRendering = false
  /// Set when `releaseRenderer()` is called while a diagram is being drawn.
  private var releasesWhenIdle = false
  /// Counts idle periods, so a release timer from an earlier one does nothing.
  private var idleGeneration = 0

  /// Renderers made so far: zero for as long as no document with a diagram has been shown.
  public private(set) var renderersMade = 0

  /// Draws with the vendored Mermaid library in a web view, found by `MermaidLibrary.locate()` when first needed.
  public convenience init() {
    self.init(idleRelease: Self.idleRelease) {
      MermaidLibrary.locate().map { WebDiagramRenderer(library: $0) }
    }
  }

  /// `makeRenderer` is called when a diagram is to be drawn and no renderer is kept; `nil` means the library is not
  /// installed.
  init(idleRelease: TimeInterval = DiagramStore.idleRelease, makeRenderer: @escaping @MainActor () -> (any DiagramRendering)?) {
    self.idleRelease = idleRelease
    self.makeRenderer = makeRenderer
  }

  /// Whether a renderer is kept.
  public var hasRenderer: Bool { renderer != nil }

  /// The result for `key`, or `nil` while it is not known: not drawn yet, or dropped from the cache.
  func result(for key: DiagramKey) -> DiagramResult? {
    if isUnavailable { return .unavailable }
    guard let index = cache.index(forKey: key) else { return nil }
    clock += 1
    cache.values[index].lastUse = clock
    return cache.values[index].result
  }

  /// Draws `key`'s diagram unless it is known or on its way, and calls `onReady` on the main queue once its result is
  /// known. When every owner waiting for it is gone before it is drawn, it is not drawn and their `onReady` is not
  /// called.
  func request(_ key: DiagramKey, owner: HighlightOwner?, onReady: @escaping @MainActor () -> Void) {
    if result(for: key) != nil {
      DispatchQueue.main.async { MainActor.assumeIsolated { onReady() } }
      return
    }
    let waiter = Waiter(owner: owner, hasOwner: owner != nil, onReady: onReady)
    if waiting[key] != nil {
      waiting[key]?.append(waiter)
      return
    }
    waiting[key] = [waiter]
    queued.append(key)
    releasesWhenIdle = false
    renderNext()
  }

  /// Lets the renderer go now if it is idle, or once it is.
  public func releaseRenderer() {
    guard !isRendering else {
      releasesWhenIdle = true
      return
    }
    renderer = nil
  }

  private func renderNext() {
    guard !isRendering else { return }
    // Requests whose pages are gone are dropped.
    while let key = queued.first, !(waiting[key]?.contains(where: \.isAlive) ?? false) {
      queued.removeFirst()
      waiting[key] = nil
    }
    guard let key = queued.first else {
      if releasesWhenIdle {
        releasesWhenIdle = false
        renderer = nil
      }
      scheduleRelease()
      return
    }
    queued.removeFirst()
    if renderer.map({ !$0.isUsable }) ?? false { renderer = nil }
    if renderer == nil && !isUnavailable {
      renderer = makeRenderer()
      if renderer == nil { isUnavailable = true } else { renderersMade += 1 }
    }
    guard let renderer else {
      finish(key, .unavailable)
      return
    }
    isRendering = true
    idleGeneration += 1
    renderer.render(source: key.source, colors: key.colors, scale: key.scale) { [weak self] result in
      self?.finish(key, result)
    }
  }

  private func finish(_ key: DiagramKey, _ result: DiagramResult) {
    isRendering = false
    insert(result, for: key)
    let waiters = waiting.removeValue(forKey: key) ?? []
    for waiter in waiters where waiter.isAlive { waiter.onReady() }
    renderNext()
  }

  private func insert(_ result: DiagramResult, for key: DiagramKey) {
    clock += 1
    if let old = cache[key] { cachedBytes -= old.result.byteCount }
    cache[key] = (result, clock)
    cachedBytes += result.byteCount
    while cachedBytes > Self.cacheBytes, cache.count > 1,
      let oldest = cache.min(by: { $0.value.lastUse < $1.value.lastUse })?.key
    {
      cachedBytes -= cache[oldest]?.result.byteCount ?? 0
      cache[oldest] = nil
    }
  }

  /// Lets the renderer go `idleRelease` from now, unless another diagram is drawn first.
  private func scheduleRelease() {
    guard renderer != nil else { return }
    idleGeneration += 1
    let generation = idleGeneration
    DispatchQueue.main.asyncAfter(deadline: .now() + idleRelease) { [weak self] in
      MainActor.assumeIsolated { self?.releaseIfIdle(since: generation) }
    }
  }

  private func releaseIfIdle(since generation: Int) {
    guard generation == idleGeneration, !isRendering else { return }
    renderer = nil
  }
}
