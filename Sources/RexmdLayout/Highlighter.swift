import Foundation
import JavaScriptCore

/// highlight.js 11 (the vendored common-languages build) running in JavaScriptCore.
///
/// The `JSContext` is made on the first call to `tokens(language:code:)`. A `Highlighter` is not thread-safe: the
/// store makes one and calls it only from its own serial queue, which is why it is `@unchecked Sendable`.
final class Highlighter: @unchecked Sendable {
  private var isLoaded = false
  private var context: JSContext?
  /// `tokenize(code, language)`: see `tokenizerSource`.
  private var tokenize: JSValue?

  /// The tokens of `code` in `language`, an empty array for a language highlight.js does not know or when
  /// highlighting fails. Ranges count UTF-16 code units from the start of `code`, never overlap, and come in order.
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

  private func loadIfNeeded() {
    guard !isLoaded else { return }
    isLoaded = true
    guard let url = Bundle.module.url(forResource: "highlight.min", withExtension: "js"),
      let script = try? String(contentsOf: url, encoding: .utf8), let context = JSContext()
    else { return }
    context.evaluateScript(Self.preludeSource)
    context.evaluateScript(script, withSourceURL: url)
    let tokenize = context.evaluateScript(Self.tokenizerSource)
    guard context.exception == nil, let tokenize, tokenize.isObject else { return }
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
