import Foundation
import RexmdSetup

/// How long the bar shows the key block's note.
let keyBlockNoteSeconds = 10.0

/// The key block's note at `now` (monotonic seconds): `KeyBlockRefresher.note` for `keyBlockNoteSeconds` from
/// `shownAt`, else nil.
func keyBlockNote(shownAt: Double?, now: Double) -> String? {
  guard let shownAt, now >= shownAt, now - shownAt < keyBlockNoteSeconds else { return nil }
  return KeyBlockRefresher.note
}

/// Rex's key block after an upgrade: at start, off the frame thread, the viewer refreshes an earlier rexmd's block in
/// init.lua when only its actions changed (`KeyBlockRefresher`, logged to viewer.log), and shows a faint note in the
/// bar, once per rexmd version, when the block needs `rexmd setup` or the refresh was undone.
extension Viewer {
  func startKeyBlockRefresh() {
    let refresher = KeyBlockRefresher.system(
      environment: ProcessInfo.processInfo.environment, log: { ViewerLog.write("key block: \($0)") })
    swipeGuard.runBeforeSwitches { [weak self] in
      guard refresher.run().showsNote else { return }
      DispatchQueue.main.async { MainActor.assumeIsolated { self?.showKeyBlockNote() } }
    }
  }

  private func showKeyBlockNote() {
    keyBlockNoteAt = monotonicSeconds()
    wake()
  }
}
