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
/// goes to the previous handler while it is still installed. Opens are never forwarded to rexmd itself or to md-viewer
/// (which may hand them back to rexmd): those go to TextEdit. A recorded md-viewer is only for uninstall to restore.
public func route(senderBundleID: String?, previousHandler: String?, handlerExists: (String) -> Bool) -> OpenRoute {
  if let senderBundleID, senderBundleID.hasPrefix(HandlerIdentity.rexBundlePrefix) { return .rexPreview }
  guard let previousHandler, isForwardable(previousHandler), handlerExists(previousHandler) else { return .textEdit }
  return .forward(bundleID: previousHandler)
}

/// Whether opens may be forwarded to `bundleID` without coming back to rexmd.
func isForwardable(_ bundleID: String) -> Bool {
  bundleID != HandlerIdentity.bundleID && bundleID != HandlerIdentity.mdViewerBundleID
}

/// The previous handler to record: md-viewer's recorded one when md-viewer is the current handler, else the current
/// one; never rexmd itself. When md-viewer is the current handler but recorded nothing usable, md-viewer itself, so
/// uninstall gives back what the user had.
public func previousHandlerToRecord(current: String?, mdViewerRecorded: String?) -> String? {
  if current == HandlerIdentity.mdViewerBundleID {
    if let mdViewerRecorded, isForwardable(mdViewerRecorded) { return mdViewerRecorded }
    return HandlerIdentity.mdViewerBundleID
  }
  return current == HandlerIdentity.bundleID ? nil : current
}

/// How one attempt to open a file ended.
public enum OpenOutcome: Equatable, Sendable {
  case opened, failed
}

/// What the handler does after an attempt to open a file.
public enum NextOpenStep: Equatable, Sendable {
  /// The file is open.
  case done
  /// Try again this way.
  case retry(OpenRoute)
  /// Every way failed; log it.
  case giveUp
}

/// The step after `attempt` ended with `outcome`. A failed preview (rexmd or rex missing, Rex not running, a stale
/// session) goes to the previous handler when one can be forwarded to, else TextEdit; a failed forward goes to
/// TextEdit; a failed TextEdit gives up. Every file ends up open somewhere when anything can open it.
public func nextOpenStep(
  after attempt: OpenRoute, outcome: OpenOutcome, previousHandler: String?, handlerExists: (String) -> Bool
) -> NextOpenStep {
  guard outcome == .failed else { return .done }
  switch attempt {
  case .rexPreview:
    return .retry(route(senderBundleID: nil, previousHandler: previousHandler, handlerExists: handlerExists))
  case .forward:
    return .retry(.textEdit)
  case .textEdit:
    return .giveUp
  }
}
