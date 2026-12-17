/// The bundle identifiers rexmd works with.
public enum HandlerIdentity {
  /// rexmd-handler.app.
  public static let bundleID = "dev.rexmd.handler"
  /// Every Rex app and its server start with this.
  public static let rexBundlePrefix = "com.superlogical.rex"
  public static let mdViewerBundleID = "com.goodbanana.rexworks.md-viewer"
  /// Where an open goes when there is no other app to forward it to.
  public static let textEditBundleID = "com.apple.TextEdit"
  /// The uniform type identifier of Markdown files.
  public static let markdownContentType = "net.daringfireball.markdown"
}

/// What the handler app does with a Markdown file it is asked to open.
public enum OpenRoute: Equatable, Sendable {
  /// Show it in a rexmd pane beside the focused Rex pane.
  case rexPreview
  /// Open it with the app that handled Markdown before rexmd.
  case forward(bundleID: String)
  /// Open it with TextEdit: there is no other handler to forward to.
  case textEdit
}

/// Where an open goes. An open sent by Rex (cmd+click on a path) becomes a preview; any other (Finder, another app)
/// goes to the previous handler while it is still installed. The previous handler is never rexmd itself, which would
/// loop.
public func route(senderBundleID: String?, previousHandler: String?, handlerExists: (String) -> Bool) -> OpenRoute {
  if let senderBundleID, senderBundleID.hasPrefix(HandlerIdentity.rexBundlePrefix) { return .rexPreview }
  guard let previousHandler, previousHandler != HandlerIdentity.bundleID, handlerExists(previousHandler) else {
    return .textEdit
  }
  return .forward(bundleID: previousHandler)
}

/// The previous handler to record: md-viewer's recorded one when md-viewer is the current handler, else the current
/// one; never rexmd itself.
public func previousHandlerToRecord(current: String?, mdViewerRecorded: String?) -> String? {
  let candidate = current == HandlerIdentity.mdViewerBundleID ? mdViewerRecorded : current
  return candidate == HandlerIdentity.bundleID ? nil : candidate
}
