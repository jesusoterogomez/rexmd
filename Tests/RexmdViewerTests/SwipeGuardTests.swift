import RexmdSetup
@testable import RexmdViewer
import Testing

@Suite struct SwipeGuardRequestTests {
  @Test func theGuardIsAskedOnlyWhenThePointerCameOrWent() {
    #expect(swipeGuardRequest(wanted: false, requested: nil, requestedAt: 0, now: 5) == nil)
    #expect(swipeGuardRequest(wanted: true, requested: nil, requestedAt: 0, now: 5) == true)
    #expect(swipeGuardRequest(wanted: true, requested: false, requestedAt: 4.9, now: 5) == true)
    #expect(swipeGuardRequest(wanted: false, requested: true, requestedAt: 4.9, now: 5) == false)
    #expect(swipeGuardRequest(wanted: false, requested: false, requestedAt: 0, now: 5) == nil)
  }

  @Test func aPointerThatStaysRenewsTheLeaseOnceASecond() {
    let renew = SwipeGuardTiming.renewSeconds
    #expect(swipeGuardRequest(wanted: true, requested: true, requestedAt: 10, now: 10 + renew / 2) == nil)
    #expect(swipeGuardRequest(wanted: true, requested: true, requestedAt: 10, now: 10 + renew) == true)
    // The renewal comes well before the lease runs out.
    #expect(renew * 2 < SwipeGuardTiming.leaseSeconds)
  }

  @Test func rexIsKnownByItsBundleID() {
    #expect(isRexApp(bundleID: "com.superlogical.rex"))
    #expect(isRexApp(bundleID: "com.superlogical.rex.beta"))
    #expect(!isRexApp(bundleID: "com.superlogical.rexmd-handler"))
    #expect(!isRexApp(bundleID: "com.apple.finder"))
    // An app with no bundle id is not taken to be another app.
    #expect(isRexApp(bundleID: nil))
  }
}
