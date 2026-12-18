/// rexmd's version, printed by `rexmd --version`. The handler app's `CFBundleShortVersionString` in Support/Info.plist
/// matches it, and `scripts/release.sh VERSION` builds only when both say VERSION.
public enum RexmdVersion {
  public static let current = "0.1.2"
}
