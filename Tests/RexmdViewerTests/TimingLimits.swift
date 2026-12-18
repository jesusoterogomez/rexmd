import Foundation

/// How many times wider a timing limit is on CI. CI runners are virtual machines, slower than a developer's Mac and
/// shared with other work, so a limit measured on a Mac fails there for no fault in the code. With `REXMD_CI=1`, which
/// the CI workflow sets, a timing limit is ten times as wide: it still catches work gone quadratic or a wait without
/// end, but not milliseconds lost to a busy host. Only limits on time are widened, never checks of what is computed.
/// The same lines are in each test target that times something.
let timingScale = ProcessInfo.processInfo.environment["REXMD_CI"] == "1" ? 10 : 1

/// `limit` in seconds, widened on CI (see `timingScale`).
func timingLimit(seconds limit: Double) -> Double { limit * Double(timingScale) }
