import Foundation
import JavaScriptCore
import os

/// Stands for whoever asked for a highlight or a diagram, such as a page. A request carries a weak reference to it, and
/// a queued request whose owners are all gone is dropped before it is highlighted or drawn.
public final class HighlightOwner: Sendable {
  public init() {}
}

/// Syntax-highlighting results for code blocks, by language and code text.
///
/// `request(language:code:onReady:)` highlights with highlight.js on a serial background queue, one request at a
/// time in the order they were made. Code over `maximumCodeLength`, or with a line over `maximumLineLength`, is
/// never highlighted: highlight.js is quadratic on long lines in some grammars. A highlight that runs longer than the
/// watchdog limit (2 s) is abandoned with no tokens, and later requests go to a fresh queue and `JSContext`; the
/// abandoned one finishes on its own and its result is dropped. The newest `cacheCapacity` results are kept.
///
/// The state is guarded by a lock, so the store can be used from any thread.
public final class HighlightStore: Sendable {
  /// Code longer than this, in UTF-16 code units, is not highlighted: its tokens are empty.
  static let maximumCodeLength = 20_000
  /// Code with a line longer than this, in UTF-16 code units, is not highlighted: its tokens are empty.
  static let maximumLineLength = 2_000
  /// Results kept; the least recently used goes first.
  static let cacheCapacity = 500

  private struct Key: Hashable, Sendable {
    var language: String
    var code: String
  }

  private struct Waiter: Sendable {
    weak var owner: HighlightOwner?
    let hasOwner: Bool
    let onReady: @MainActor () -> Void

    var isAlive: Bool { !hasOwner || owner != nil }
  }

  /// A serial queue and the highlighter used only on it.
  private final class Worker: Sendable {
    let queue = DispatchQueue(label: "rexmd.highlight", qos: .utility)
    let highlighter: Highlighter

    init(script: String?) { highlighter = Highlighter(script: script) }
  }

  /// Results by key, dropping the least recently used beyond `cacheCapacity`.
  private struct Cache: Sendable {
    private var entries: [Key: (tokens: [HighlightToken], lastUse: UInt64)] = [:]
    private var clock: UInt64 = 0

    mutating func tokens(for key: Key) -> [HighlightToken]? {
      guard let index = entries.index(forKey: key) else { return nil }
      clock += 1
      entries.values[index].lastUse = clock
      return entries.values[index].tokens
    }

    mutating func insert(_ tokens: [HighlightToken], for key: Key) {
      clock += 1
      entries[key] = (tokens, clock)
      if entries.count > HighlightStore.cacheCapacity,
        let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key
      {
        entries[oldest] = nil
      }
    }
  }

  private struct State: Sendable {
    var cache = Cache()
    /// Callbacks for the keys queued or being highlighted.
    var waiting: [Key: [Waiter]] = [:]
    /// Keys to highlight, oldest first.
    var queued: [Key] = []
    var worker: Worker
    /// Whether `worker` is working through `queued`.
    var isDraining = false
    /// The key being highlighted and the number of that run, which the watchdog checks.
    var running: (key: Key, run: Int)?
    var runs = 0
    var loadError: String?
  }

  private let state: OSAllocatedUnfairLock<State>
  private let watchdogLimit: Duration
  private let script: String?
  private let beforeHighlight: (@Sendable (_ language: String, _ code: String) -> Void)?

  public convenience init() {
    self.init(watchdogLimit: .seconds(2))
  }

  /// `script` replaces the embedded highlight.js and `beforeHighlight` runs on the queue before each highlight,
  /// inside the watchdog's time; both are for tests.
  init(
    watchdogLimit: Duration, script: String? = nil,
    beforeHighlight: (@Sendable (_ language: String, _ code: String) -> Void)? = nil
  ) {
    self.watchdogLimit = watchdogLimit
    self.script = script
    self.beforeHighlight = beforeHighlight
    state = OSAllocatedUnfairLock(initialState: State(worker: Worker(script: script)))
  }

  convenience init(script: String) {
    self.init(watchdogLimit: .seconds(2), script: script)
  }

  convenience init(beforeHighlight: @escaping @Sendable (_ language: String, _ code: String) -> Void) {
    self.init(watchdogLimit: .seconds(2), beforeHighlight: beforeHighlight)
  }

  /// Why highlight.js could not be loaded, set the first time loading fails; every request then yields no tokens.
  public var loadError: String? { state.withLock { $0.loadError } }

  /// The tokens for `code` in `language`, or `nil` when none are known: not highlighted yet, or dropped from the
  /// cache. Empty for a language highlight.js does not know and for code over the size limits.
  public func tokens(language: String, code: String) -> [HighlightToken]? {
    let key = Key(language: language, code: code)
    return state.withLock { $0.cache.tokens(for: key) }
  }

  /// Highlights started so far. A key is highlighted at most once while it stays cached.
  var highlightCount: Int { state.withLock { $0.runs } }

  /// Starts highlighting on a background queue; calls `onReady` on the main queue when new tokens exist.
  ///
  /// A pair already known or being highlighted is not highlighted again; `onReady` is still called exactly once,
  /// on the main queue, once its tokens are known.
  public func request(language: String, code: String, onReady: @escaping @MainActor () -> Void) {
    request(language: language, code: code, owner: nil, onReady: onReady)
  }

  /// Like `request(language:code:onReady:)`, on behalf of `owner`: when every owner waiting for the pair is gone
  /// before it is highlighted, it is not highlighted and their `onReady` is not called.
  func request(language: String, code: String, owner: HighlightOwner?, onReady: @escaping @MainActor () -> Void) {
    enum Next { case notify, wait, start(Worker) }
    let key = Key(language: language, code: code)
    let isTooLarge = Self.exceedsLimits(code)
    let waiter = Waiter(owner: owner, hasOwner: owner != nil, onReady: onReady)
    let next = state.withLock { state -> Next in
      if state.cache.tokens(for: key) != nil { return .notify }
      if isTooLarge {
        state.cache.insert([], for: key)
        return .notify
      }
      if state.waiting[key] != nil {
        state.waiting[key]?.append(waiter)
        return .wait
      }
      state.waiting[key] = [waiter]
      state.queued.append(key)
      guard !state.isDraining else { return .wait }
      state.isDraining = true
      return .start(state.worker)
    }
    switch next {
    case .notify: DispatchQueue.main.async { onReady() }
    case .wait: break
    case .start(let worker): drain(on: worker)
    }
  }

  /// Whether `code` is over `maximumCodeLength` or has a line over `maximumLineLength`.
  private static func exceedsLimits(_ code: String) -> Bool {
    var total = 0, line = 0
    for unit in code.utf16 {
      total += 1
      line = unit == 0x0A ? 0 : line + 1
      if total > maximumCodeLength || line > maximumLineLength { return true }
    }
    return false
  }

  /// Highlights the queued keys one after another on `worker`'s queue, until none is left or `worker` is replaced.
  private func drain(on worker: Worker) {
    worker.queue.async { [self] in
      while let run = nextRun(on: worker) {
        // Loading highlight.js on first use is not part of a highlight's time.
        worker.highlighter.loadIfNeeded()
        let watchdog = DispatchWorkItem { [self] in abandon(run: run.number, on: worker) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.interval(watchdogLimit), execute: watchdog)
        beforeHighlight?(run.key.language, run.key.code)
        let tokens = worker.highlighter.tokens(language: run.key.language, code: run.key.code)
        watchdog.cancel()
        let loadError = worker.highlighter.loadError
        let finished = state.withLock { state -> [@MainActor () -> Void]? in
          // Abandoned by the watchdog meanwhile: the key and its callbacks were already handled.
          guard state.worker === worker, state.running?.run == run.number else { return nil }
          state.running = nil
          state.loadError = state.loadError ?? loadError
          state.cache.insert(tokens, for: run.key)
          return state.waiting.removeValue(forKey: run.key)?.map(\.onReady) ?? []
        }
        guard let finished else { return }
        Self.callOnMain(finished)
      }
    }
  }

  /// The next queued key with a live waiter, recorded as running, or `nil` when none is left or `worker` was
  /// replaced. Keys whose waiters are all gone are dropped on the way.
  private func nextRun(on worker: Worker) -> (key: Key, number: Int)? {
    state.withLock { state in
      guard state.worker === worker else { return nil }
      while !state.queued.isEmpty {
        let key = state.queued.removeFirst()
        guard let waiters = state.waiting[key] else { continue }
        guard waiters.contains(where: \.isAlive) else {
          state.waiting[key] = nil
          continue
        }
        state.runs += 1
        state.running = (key, state.runs)
        return (key, state.runs)
      }
      state.isDraining = false
      return nil
    }
  }

  /// Called by the watchdog: when run `number` is still running on `worker`, gives its key no tokens, calls its
  /// waiters, and moves the queued keys to a fresh worker.
  private func abandon(run number: Int, on worker: Worker) {
    let result = state.withLock { state -> (callbacks: [@MainActor () -> Void], next: Worker?)? in
      guard state.worker === worker, let running = state.running, running.run == number else { return nil }
      state.running = nil
      state.cache.insert([], for: running.key)
      let callbacks = state.waiting.removeValue(forKey: running.key)?.map(\.onReady) ?? []
      state.worker = Worker(script: script)
      guard !state.queued.isEmpty else {
        state.isDraining = false
        return (callbacks, nil)
      }
      return (callbacks, state.worker)
    }
    guard let result else { return }
    Self.callOnMain(result.callbacks)
    if let next = result.next { drain(on: next) }
  }

  private static func callOnMain(_ callbacks: [@MainActor () -> Void]) {
    guard !callbacks.isEmpty else { return }
    DispatchQueue.main.async {
      for callback in callbacks { callback() }
    }
  }

  private static func interval(_ duration: Duration) -> DispatchTimeInterval {
    let (seconds, attoseconds) = duration.components
    return .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
  }
}

/// highlight.js 11 (the vendored common-languages build) running in JavaScriptCore.
///
/// The `JSContext` is made on the first call to `tokens(language:code:)`. A `Highlighter` is not thread-safe: the
/// store calls each one only from its worker's serial queue, which is why it is `@unchecked Sendable`.
final class Highlighter: @unchecked Sendable {
  /// The script to load; `nil` for the embedded highlight.js.
  private let script: String?
  private var isLoaded = false
  private var context: JSContext?
  /// `tokenize(code, language)`: see `tokenizerSource`.
  private var tokenize: JSValue?
  /// Why loading failed, once it has.
  private(set) var loadError: String?

  init(script: String? = nil) {
    self.script = script
  }

  /// The vendored highlight.js, compiled into the binary, compressed, by `scripts/embed-highlightjs.sh`.
  static var embeddedScript: Data? {
    guard let compressed = Data(base64Encoded: embeddedHighlightJSBase64, options: .ignoreUnknownCharacters) else {
      return nil
    }
    return try? (compressed as NSData).decompressed(using: .lzfse) as Data
  }

  /// The tokens of `code` in `language`, an empty array for a language highlight.js does not know, when
  /// highlighting fails or when highlight.js could not be loaded. Ranges count UTF-16 code units from the start of
  /// `code`, never overlap, and come in order.
  func tokens(language: String, code: String) -> [HighlightToken] {
    loadIfNeeded()
    guard let context, let tokenize else { return [] }
    context.exception = nil
    // The code and the language come from the document, so they reach JavaScript only as argument values.
    guard let result = tokenize.call(withArguments: [code, language]), context.exception == nil, result.isArray,
      let flat = result.toArray()
    else { return [] }
    var tokens: [HighlightToken] = []
    tokens.reserveCapacity(flat.count / 3)
    var index = 0
    while index + 2 < flat.count {
      if let start = (flat[index] as? NSNumber)?.intValue, let end = (flat[index + 1] as? NSNumber)?.intValue,
        let scope = flat[index + 2] as? String, start < end
      {
        tokens.append(HighlightToken(range: start..<end, scope: scope))
      }
      index += 3
    }
    return tokens
  }

  /// Makes the context and loads highlight.js, the first time only.
  func loadIfNeeded() {
    guard !isLoaded else { return }
    isLoaded = true
    guard let source = script ?? Self.embeddedScript.flatMap({ String(data: $0, encoding: .utf8) }) else {
      loadError = "the embedded highlight.js could not be decoded"
      return
    }
    guard let context = JSContext() else {
      loadError = "JavaScriptCore could not make a context"
      return
    }
    context.evaluateScript(Self.preludeSource)
    context.evaluateScript(source, withSourceURL: URL(string: "rexmd:highlight.min.js"))
    if let exception = context.exception {
      loadError = "highlight.js failed to load: \(exception.toString() ?? "unknown error")"
      return
    }
    let defined = context.evaluateScript(
      "typeof hljs === 'object' && typeof hljs.highlight === 'function' && typeof hljs.getLanguage === 'function'")
    guard defined?.toBool() == true else {
      loadError = "highlight.js did not define hljs"
      return
    }
    let tokenize = context.evaluateScript(Self.tokenizerSource)
    guard context.exception == nil, let tokenize, tokenize.isObject else {
      loadError = "the highlight.js tokenizer failed to load"
      return
    }
    self.context = context
    self.tokenize = tokenize
  }

  /// highlight.js writes warnings with `console`, which JavaScriptCore does not have; they are dropped.
  private static let preludeSource = """
    var console = { log: function () {}, info: function () {}, warn: function () {}, error: function () {},
      debug: function () {} };
    """

  /// A function of the code and the language name. It returns `null` for a language highlight.js does not know
  /// (`getLanguage` also resolves aliases such as `js` or `yml`), and otherwise a flat array of
  /// `start, end, scope` triples, one per run of characters with the same innermost scope.
  ///
  /// It walks the token tree highlight.js builds while highlighting (`result._emitter.rootNode`), whose nodes are
  /// `{ scope, children }` and whose leaves are the code's text in order, rather than parsing the HTML: offsets are
  /// then string lengths, which count UTF-16 code units. A sub-language's root (`language:xml`) adds no scope. When
  /// the leaves do not add up to the whole code, as after an error, the result is `null`.
  private static let tokenizerSource = """
    (function (code, language) {
      if (typeof code !== "string" || typeof language !== "string" || !hljs.getLanguage(language)) { return null; }
      var result = hljs.highlight(code, { language: language, ignoreIllegals: true });
      if (result.errorRaised || !result._emitter || !result._emitter.rootNode) { return null; }
      var flat = [], offset = 0;
      function walk(node, scope) {
        if (typeof node === "string") {
          var end = offset + node.length;
          if (scope) {
            var count = flat.length;
            if (count > 0 && flat[count - 2] === offset && flat[count - 1] === scope) {
              flat[count - 2] = end;
            } else {
              flat.push(offset, end, scope);
            }
          }
          offset = end;
          return;
        }
        var inner = typeof node.scope === "string" && node.scope.indexOf("language:") !== 0 ? node.scope : scope;
        var children = node.children || [];
        for (var i = 0; i < children.length; i++) { walk(children[i], inner); }
      }
      walk(result._emitter.rootNode, null);
      return offset === code.length ? flat : null;
    })
    """
}
