import XCTest
import KoffeeLidCore

final class ChargerArmTests: XCTestCase {
    private let plugged = BatteryState(percent: 80, onBattery: false)
    private let unplugged = BatteryState(percent: 80, onBattery: true)

    private func settled(_ state: BatteryState) -> ChargerArm {
        var c = ChargerArm()
        _ = c.reading(state, at: 0)
        return c
    }

    // MARK: when the power source counts

    /// At launch the Mac is already plugged in or not: the first reading counts at once.
    func testTheFirstReadingCountsAtOnce() {
        var c = ChargerArm()
        XCTAssertEqual(c.reading(plugged, at: 0), true)
        XCTAssertEqual(c.pluggedIn, true)
        XCTAssertNil(c.deadline)
    }

    func testAChangeCountsOnlyOnceItHasHeld() {
        var c = settled(unplugged)
        XCTAssertNil(c.reading(plugged, at: 10))
        XCTAssertEqual(c.pluggedIn, false)
        XCTAssertEqual(c.deadline, 10 + ChargerArm.settleSeconds)
        XCTAssertNil(c.tick(at: 10 + ChargerArm.settleSeconds - 0.1))
        XCTAssertEqual(c.tick(at: 10 + ChargerArm.settleSeconds), true)
        XCTAssertEqual(c.pluggedIn, true)
        XCTAssertNil(c.deadline)
    }

    /// A connector that drops for a moment, or a dock renegotiating its power, changes nothing.
    func testAFlickerChangesNothing() {
        var c = settled(plugged)
        XCTAssertNil(c.reading(unplugged, at: 10))
        XCTAssertNil(c.reading(plugged, at: 11))
        XCTAssertNil(c.deadline)
        XCTAssertNil(c.tick(at: 30))
        XCTAssertEqual(c.pluggedIn, true)
    }

    /// Power-source notifications also arrive at every change of charge: they do not restart the wait.
    func testAChargeTickDoesNotRestartTheWait() {
        var c = settled(unplugged)
        _ = c.reading(plugged, at: 10)
        XCTAssertNil(c.reading(BatteryState(percent: 81, onBattery: false), at: 11))
        XCTAssertEqual(c.deadline, 10 + ChargerArm.settleSeconds)
    }

    func testAReadingAfterTheWaitCountsAtOnce() {
        var c = settled(unplugged)
        _ = c.reading(plugged, at: 10)
        XCTAssertEqual(c.reading(plugged, at: 10 + ChargerArm.settleSeconds + 1), true)
        XCTAssertNil(c.deadline)
    }

    /// macOS reporting no battery at all says nothing about the charger.
    func testAMissingReadingChangesNothing() {
        var c = settled(plugged)
        XCTAssertNil(c.reading(nil, at: 5))
        XCTAssertEqual(c.pluggedIn, true)
        XCTAssertNil(c.deadline)
        var fresh = ChargerArm()
        XCTAssertNil(fresh.reading(nil, at: 0))
        XCTAssertNil(fresh.pluggedIn)
    }

    // MARK: what it asks of the manual mode

    func testPluggingInArmsAnOffMac() {
        XCTAssertEqual(ChargerArm.action(pluggedIn: true, enabled: true, mode: .off, chargerHoldsMode: false), .arm)
    }

    func testPluggingInLeavesAModeTheUserChose() {
        XCTAssertNil(ChargerArm.action(pluggedIn: true, enabled: true, mode: .armed, chargerHoldsMode: false))
        XCTAssertNil(ChargerArm.action(pluggedIn: true, enabled: true, mode: .caffeinate, chargerHoldsMode: false))
    }

    func testTheSwitchOffArmsNothing() {
        XCTAssertNil(ChargerArm.action(pluggedIn: true, enabled: false, mode: .off, chargerHoldsMode: false))
    }

    func testUnpluggingReleasesTheChargersMode() {
        XCTAssertEqual(ChargerArm.action(pluggedIn: false, enabled: true, mode: .caffeinate, chargerHoldsMode: true), .release)
    }

    /// Once the user has chosen a mode, the mode is theirs and unplugging leaves it.
    func testUnpluggingLeavesAModeTheUserChose() {
        XCTAssertNil(ChargerArm.action(pluggedIn: false, enabled: true, mode: .caffeinate, chargerHoldsMode: false))
        XCTAssertNil(ChargerArm.action(pluggedIn: false, enabled: true, mode: .armed, chargerHoldsMode: false))
    }

    func testTurningTheSwitchOffReleasesTheChargersMode() {
        XCTAssertEqual(ChargerArm.action(pluggedIn: true, enabled: false, mode: .caffeinate, chargerHoldsMode: true), .release)
    }

    func testAModeTheChargerHoldsStaysWhilePluggedIn() {
        XCTAssertNil(ChargerArm.action(pluggedIn: true, enabled: true, mode: .caffeinate, chargerHoldsMode: true))
    }

    func testOnBatteryNothingArms() {
        XCTAssertNil(ChargerArm.action(pluggedIn: false, enabled: true, mode: .off, chargerHoldsMode: false))
    }
}
