import XCTest
import KoffeeLidCore

final class ClosedLidReminderTests: XCTestCase {
    private let everythingOn = ClosedLidReminder.Switches(chargerUnplugged: true, displaysChanged: true)

    private func onAC(_ r: inout ClosedLidReminder) { _ = r.powerSource(BatteryState(percent: 80, onBattery: false)) }
    private func onBattery(_ r: inout ClosedLidReminder) { _ = r.powerSource(BatteryState(percent: 80, onBattery: true)) }
    private let hold = ClosedLidReminder.holdSeconds

    /// A trigger, then its decision once held, on a Mac that stays armed with the lid closed and no power change
    /// settling: true when it played.
    private func plays(_ r: inout ClosedLidReminder, _ trigger: ClosedLidReminder.Trigger,
                       switches: ClosedLidReminder.Switches? = nil, at now: TimeInterval) -> Bool {
        guard r.request(trigger, armed: true, lidClosed: true, switches: switches ?? everythingOn, now: now) else { return false }
        return r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: now + hold) == .play(trigger)
    }

    // MARK: the charger

    func testTheChargerGoingAwayIsAnUnplug() {
        var r = ClosedLidReminder()
        onAC(&r)
        XCTAssertTrue(r.powerSource(BatteryState(percent: 80, onBattery: true)))
    }

    /// Power-source notifications also arrive at every change of charge: only the switch to battery counts.
    func testAChargeTickOnBatteryIsNotAnUnplug() {
        var r = ClosedLidReminder()
        onAC(&r)
        XCTAssertTrue(r.powerSource(BatteryState(percent: 80, onBattery: true)))
        XCTAssertFalse(r.powerSource(BatteryState(percent: 79, onBattery: true)))
        XCTAssertFalse(r.powerSource(BatteryState(percent: 78, onBattery: true)))
    }

    func testPluggingInIsNotAnUnplug() {
        var r = ClosedLidReminder()
        _ = r.powerSource(BatteryState(percent: 50, onBattery: true))
        XCTAssertFalse(r.powerSource(BatteryState(percent: 50, onBattery: false)))
    }

    /// The first reading has nothing to compare with, and a missing reading is not a charger going away.
    func testAnUnknownPreviousStateIsNotAnUnplug() {
        var r = ClosedLidReminder()
        XCTAssertFalse(r.powerSource(BatteryState(percent: 50, onBattery: true)))
        var s = ClosedLidReminder()
        onAC(&s)
        XCTAssertFalse(s.powerSource(nil))
        XCTAssertFalse(s.powerSource(BatteryState(percent: 50, onBattery: true)))
    }

    // MARK: when it plays

    func testOnlyAnArmedMacWithTheLidClosedAsks() {
        var r = ClosedLidReminder()
        XCTAssertFalse(r.request(.displaysChanged, armed: false, lidClosed: true, switches: everythingOn, now: 100))
        XCTAssertFalse(r.request(.displaysChanged, armed: true, lidClosed: false, switches: everythingOn, now: 200))
        XCTAssertTrue(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn, now: 300))
    }

    func testTheSoundWaitsForTheHold() {
        var r = ClosedLidReminder()
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: 100), .nothing)
        XCTAssertTrue(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn, now: 100))
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: 100), .wait(until: 100 + hold))
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: 100 + hold), .play(.displaysChanged))
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: 101 + hold), .nothing)
    }

    func testEachTriggerHasItsOwnSwitch() {
        var r = ClosedLidReminder()
        onBattery(&r)
        let noCharger = ClosedLidReminder.Switches(chargerUnplugged: false, displaysChanged: true)
        let noDisplays = ClosedLidReminder.Switches(chargerUnplugged: true, displaysChanged: false)
        XCTAssertFalse(plays(&r, .chargerUnplugged, switches: noCharger, at: 100))
        XCTAssertFalse(plays(&r, .displaysChanged, switches: noDisplays, at: 200))
        XCTAssertTrue(plays(&r, .displaysChanged, switches: noCharger, at: 300))
        XCTAssertTrue(plays(&r, .chargerUnplugged, switches: noDisplays, at: 400))
    }

    /// A dock unplugged with two displays on it: two display changes then the charger, within about a second.
    func testADockUnplugPlaysOnce() {
        var r = ClosedLidReminder()
        r.lidClosed(now: 0)
        onAC(&r)
        XCTAssertTrue(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn, now: 5000.00))
        XCTAssertFalse(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn, now: 5000.24))
        onBattery(&r)
        XCTAssertFalse(r.request(.chargerUnplugged, armed: true, lidClosed: true, switches: everythingOn, now: 5001.12))
        let settles = 5001.12 + ChargerArm.settleSeconds
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: settles, now: 5000 + hold), .wait(until: settles))
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: settles), .play(.displaysChanged))
        XCTAssertFalse(r.request(.chargerUnplugged, armed: true, lidClosed: true, switches: everythingOn, now: settles + 0.5))
    }

    /// The charger's own Armed + screen on, the dock unplugged: the arm ends with the unplug, and the sound
    /// would say the opposite.
    func testAnUnplugThatEndsTheArmIsSilent() {
        var r = ClosedLidReminder()
        r.lidClosed(now: 0)
        onAC(&r)
        XCTAssertTrue(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn, now: 100))
        onBattery(&r)
        let settles = 101 + ChargerArm.settleSeconds
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: settles, now: 100 + hold), .wait(until: settles))
        XCTAssertEqual(r.decide(armed: false, lidClosed: true, powerSettlesAt: nil, now: settles), .silent(.displaysChanged, .notArmed))
    }

    /// A connector that drops for a moment: the Mac was not taken anywhere.
    func testAChargerBackBeforeTheHoldIsSilent() {
        var r = ClosedLidReminder()
        onAC(&r)
        onBattery(&r)
        XCTAssertTrue(r.request(.chargerUnplugged, armed: true, lidClosed: true, switches: everythingOn, now: 100))
        onAC(&r)
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: 100 + hold), .silent(.chargerUnplugged, .chargerBack))
    }

    func testALidOpenedBeforeTheHoldIsSilent() {
        var r = ClosedLidReminder()
        XCTAssertTrue(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn, now: 100))
        XCTAssertEqual(r.decide(armed: true, lidClosed: false, powerSettlesAt: nil, now: 100 + hold), .silent(.displaysChanged, .lidOpen))
    }

    func testPlaysAgainOnceTheQuietWindowHasPassed() {
        var r = ClosedLidReminder()
        XCTAssertTrue(plays(&r, .displaysChanged, at: 100))
        let played = 100 + hold
        XCTAssertFalse(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn,
                                 now: played + ClosedLidReminder.quietSeconds - 0.01))
        XCTAssertTrue(plays(&r, .displaysChanged, at: played + ClosedLidReminder.quietSeconds))
    }

    /// A refused trigger does not start a quiet window of its own, nor does a silent one.
    func testARefusedOrSilentTriggerDoesNotSilenceTheNextOne() {
        var r = ClosedLidReminder()
        onBattery(&r)
        XCTAssertFalse(r.request(.displaysChanged, armed: false, lidClosed: true, switches: everythingOn, now: 100))
        XCTAssertTrue(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn, now: 100.5))
        XCTAssertEqual(r.decide(armed: true, lidClosed: false, powerSettlesAt: nil, now: 100.5 + hold), .silent(.displaysChanged, .lidOpen))
        XCTAssertTrue(plays(&r, .chargerUnplugged, at: 103))
    }

    /// The lid-close sound has just played: an unplug right behind it is the same moment.
    func testTheLidCloseSoundCountsAsTheLastSound() {
        var r = ClosedLidReminder()
        onBattery(&r)
        r.lidClosed(now: 100)
        r.soundPlayed(now: 100)
        XCTAssertFalse(r.request(.chargerUnplugged, armed: true, lidClosed: true, switches: everythingOn, now: 102))
    }

    /// The lid reopened and closed again inside the hold: the close's own sound has said it.
    func testANewCloseDropsAPendingSound() {
        var r = ClosedLidReminder()
        XCTAssertTrue(r.request(.displaysChanged, armed: true, lidClosed: true, switches: everythingOn, now: 100))
        r.lidClosed(now: 101)
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: 100 + hold), .nothing)
        onBattery(&r)
        XCTAssertTrue(r.request(.chargerUnplugged, armed: true, lidClosed: true, switches: everythingOn, now: 102))
        r.soundPlayed(now: 102.5)
        XCTAssertEqual(r.decide(armed: true, lidClosed: true, powerSettlesAt: nil, now: 102 + hold), .nothing)
    }

    /// Closing the lid on an external display rearranges the displays: that is the close, not an unplug.
    func testTheDisplaysRearrangingAfterTheLidClosesDoNotPlay() {
        var r = ClosedLidReminder()
        r.lidClosed(now: 100)
        XCTAssertFalse(plays(&r, .displaysChanged, at: 101))
        XCTAssertFalse(plays(&r, .displaysChanged, at: 100 + ClosedLidReminder.lidCloseSettleSeconds - 0.01))
        XCTAssertTrue(plays(&r, .displaysChanged, at: 100 + ClosedLidReminder.lidCloseSettleSeconds))
    }

    /// The charger is a physical act even right after the close (the lid-close sound stands by on an external display).
    func testTheChargerRightAfterTheLidClosesPlays() {
        var r = ClosedLidReminder()
        onBattery(&r)
        r.lidClosed(now: 100)
        XCTAssertTrue(plays(&r, .chargerUnplugged, at: 101))
    }
}
