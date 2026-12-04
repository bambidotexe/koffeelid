import XCTest
import KoffeeLidCore

final class BrightnessRecoveryTests: XCTestCase {
    private let saved = BrightnessRecovery(displayID: 1, brightness: 0.6, released: true)

    // MARK: the record

    func testDarkeningSavesTheLevelThePanelHas() {
        let r = BrightnessRecovery.darkening(displayID: 1, current: 0.6, existing: nil)
        XCTAssertEqual(r, BrightnessRecovery(displayID: 1, brightness: 0.6, released: nil))
    }

    /// The lid closes again before the restore took: the panel reads dark, and the level to put back is still
    /// the one it had before the first darkening.
    func testDarkeningWhileARestoreIsPendingKeepsTheSavedLevel() {
        let r = BrightnessRecovery.darkening(displayID: 1, current: 0, existing: saved)
        XCTAssertEqual(r, BrightnessRecovery(displayID: 1, brightness: 0.6, released: nil))
    }

    func testARecordForAnotherPanelIsNotKept() {
        let r = BrightnessRecovery.darkening(displayID: 2, current: 0.4, existing: saved)
        XCTAssertEqual(r, BrightnessRecovery(displayID: 2, brightness: 0.4, released: nil))
    }

    func testAReadingCountsWhenItShowsTheSavedLevel() {
        XCTAssertFalse(saved.isRestored(reading: nil))
        XCTAssertFalse(saved.isRestored(reading: 0))
        XCTAssertFalse(saved.isRestored(reading: 0.08), "a very low panel is not restored")
        XCTAssertTrue(saved.isRestored(reading: 0.6))
        XCTAssertTrue(saved.isRestored(reading: 0.57), "auto-brightness moves the level a little")
        XCTAssertTrue(saved.isRestored(reading: 0.9), "brighter than saved is the user's or macOS's own choice")
    }

    func testAPanelSavedDarkCountsOnceItReads() {
        let dark = BrightnessRecovery(displayID: 1, brightness: 0, released: true)
        XCTAssertTrue(dark.isRestored(reading: 0))
        XCTAssertFalse(dark.isRestored(reading: nil))
    }

    // MARK: the launch

    func testALaunchReadsARecordWithoutReleaseAsAPanelLeftDark() throws {
        XCTAssertFalse(BrightnessRecovery.leftDark(nil))
        XCTAssertTrue(BrightnessRecovery.leftDark(try JSONEncoder().encode(BrightnessRecovery(displayID: 1, brightness: 0.5))))
        XCTAssertFalse(BrightnessRecovery.leftDark(try JSONEncoder().encode(saved)), "a clean exit with a restore still pending")
    }

    func testALaunchReadsAnOlderOrUnreadableRecordAsAPanelLeftDark() {
        XCTAssertTrue(BrightnessRecovery.leftDark(Data(#"{"displayID":1,"brightness":0.5}"#.utf8)))
        XCTAssertTrue(BrightnessRecovery.leftDark(Data("not json".utf8)))
    }

    // MARK: the restore

    /// The lid closed on an external display: the panel is off and a level set now would be lost.
    func testAPanelThatIsOffIsWaitedFor() {
        var r = BrightnessRestore()
        XCTAssertEqual(r.look(reading: nil, saved: saved, lidClosed: false, now: 0), .wait)
        XCTAssertEqual(r.look(reading: nil, saved: saved, lidClosed: false, now: 5), .wait)
    }

    func testADarkPanelGetsTheLevelThenHoldsItBeforeTheRestoreCounts() {
        var r = BrightnessRestore()
        XCTAssertEqual(r.look(reading: 0, saved: saved, lidClosed: false, now: 0), .set)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 0), .wait)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 0.5), .wait)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: BrightnessRecovery.confirmSeconds), .done)
    }

    /// macOS brings the panel back at its own level, the dark one, just after the level was set.
    func testAPanelThatGoesDarkAgainGetsTheLevelAgain() {
        var r = BrightnessRestore()
        XCTAssertEqual(r.look(reading: 0, saved: saved, lidClosed: false, now: 0), .set)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 0), .wait)
        XCTAssertEqual(r.look(reading: 0, saved: saved, lidClosed: false, now: 0.5), .set)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 0.5), .wait)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 1), .wait, "the hold starts again")
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 0.5 + BrightnessRecovery.confirmSeconds), .done)
    }

    /// The arm ended behind the closed lid: the panel is on and dark, and stays dark until the lid opens.
    func testAClosedLidKeepsThePanelDark() {
        var r = BrightnessRestore()
        XCTAssertEqual(r.look(reading: 0, saved: saved, lidClosed: true, now: 0), .wait)
        XCTAssertEqual(r.look(reading: 0, saved: saved, lidClosed: true, now: 5), .wait)
        XCTAssertEqual(r.look(reading: 0, saved: saved, lidClosed: false, now: 6), .set, "the lid opened")
    }

    func testALidClosingDuringTheHoldStartsItAgain() {
        var r = BrightnessRestore()
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 0), .wait)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: true, now: 0.5), .wait)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 1), .wait)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 1 + BrightnessRecovery.confirmSeconds), .done)
    }

    func testAPanelThatGoesOffAgainStartsTheHoldAgain() {
        var r = BrightnessRestore()
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 0), .wait)
        XCTAssertEqual(r.look(reading: nil, saved: saved, lidClosed: false, now: 0.5), .wait)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 1), .wait)
        XCTAssertEqual(r.look(reading: 0.6, saved: saved, lidClosed: false, now: 1 + BrightnessRecovery.confirmSeconds), .done)
    }
}
