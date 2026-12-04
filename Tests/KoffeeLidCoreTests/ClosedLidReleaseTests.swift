import XCTest
import KoffeeLidCore

final class ClosedLidReleaseTests: XCTestCase {
    private let ac = BatteryState(percent: 90, onBattery: false)
    private let battery = BatteryState(percent: 90, onBattery: true)

    func testAnOpenLidNeedsNothing() {
        XCTAssertEqual(ClosedLidRelease.decide(lidClosed: false, externalDisplay: false, battery: battery), .nothing)
        XCTAssertEqual(ClosedLidRelease.decide(lidClosed: nil, externalDisplay: false, battery: battery), .nothing)
    }

    /// The charger's Armed + screen on released by the unplug, nothing at work: the closed Mac locks and sleeps.
    func testAClosedLidOnBatteryLocksAndSleeps() {
        XCTAssertEqual(ClosedLidRelease.decide(lidClosed: true, externalDisplay: false, battery: battery), .lockAndSleep)
    }

    /// The work ended behind a closed lid on the charger, no display: a closed MacBook sleeps on AC too.
    func testAClosedLidOnACWithNoDisplayLocksAndSleeps() {
        XCTAssertEqual(ClosedLidRelease.decide(lidClosed: true, externalDisplay: false, battery: ac), .lockAndSleep)
    }

    /// The owner works on the external display with the lid shut: macOS keeps it running, nothing locks.
    func testAnExternalDisplayOnACIsClosedDisplayMode() {
        XCTAssertEqual(ClosedLidRelease.decide(lidClosed: true, externalDisplay: true, battery: ac), .closedDisplayMode)
    }

    /// A dock unplugged behind the closed lid: the list still shows its display, but the power went with it.
    func testADisplayListedOnBatteryLocksAndSleeps() {
        XCTAssertEqual(ClosedLidRelease.decide(lidClosed: true, externalDisplay: true, battery: battery), .lockAndSleep)
    }

    func testNoPowerReadingIsNoProofOfAC() {
        XCTAssertEqual(ClosedLidRelease.decide(lidClosed: true, externalDisplay: true, battery: nil), .lockAndSleep)
    }
}
