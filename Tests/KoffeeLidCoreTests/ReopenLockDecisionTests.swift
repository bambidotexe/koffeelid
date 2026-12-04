import XCTest
import KoffeeLidCore

final class ReopenLockDecisionTests: XCTestCase {
    func testLocksWhenTheLidOpensWithNoExternalDisplay() {
        var d = ReopenLockDecision()
        XCTAssertTrue(d.lidOpened(externalDisplay: false, now: 100))
    }

    func testSkipsTheLockWhenTheLidOpensOnAnExternalDisplay() {
        var d = ReopenLockDecision()
        XCTAssertFalse(d.lidOpened(externalDisplay: true, now: 100))
    }

    /// The charger feeding the external display is unplugged while the lid is closed; macOS only
    /// reports the topology change ~130 ms after the lid-open notification, so the session — hidden
    /// behind a closed lid with no display at all — must still lock.
    func testLocksWhenTheDisplayTurnsOutToHaveBeenGoneAtTheReopen() {
        var d = ReopenLockDecision()
        XCTAssertFalse(d.lidOpened(externalDisplay: true, now: 100))
        XCTAssertTrue(d.externalDisplayGone(lidOpen: true, now: 100.13))
    }

    func testTheLateLockFiresOnlyOnce() {
        var d = ReopenLockDecision()
        _ = d.lidOpened(externalDisplay: true, now: 100)
        XCTAssertTrue(d.externalDisplayGone(lidOpen: true, now: 100.13))
        XCTAssertFalse(d.externalDisplayGone(lidOpen: true, now: 100.2))
    }

    /// Unplugging the display long after a clamshell reopen is an ordinary act, not a hidden session.
    func testDoesNotLockWhenTheDisplayGoesAwayAfterTheGraceWindow() {
        var d = ReopenLockDecision(graceSeconds: 2)
        _ = d.lidOpened(externalDisplay: true, now: 100)
        XCTAssertFalse(d.externalDisplayGone(lidOpen: true, now: 102.01))
    }

    func testDoesNotLockWhenTheDisplayGoesAwayWhileTheLidIsStillClosed() {
        var d = ReopenLockDecision()
        _ = d.lidOpened(externalDisplay: true, now: 100)
        // The lid closed again in between: the reopen it skipped is over.
        d.lidClosed(armed: true)
        XCTAssertFalse(d.externalDisplayGone(lidOpen: false, now: 100.5))
    }

    func testAReopenThatLockedLeavesNothingPending() {
        var d = ReopenLockDecision()
        XCTAssertTrue(d.lidOpened(externalDisplay: false, now: 100))
        XCTAssertFalse(d.externalDisplayGone(lidOpen: true, now: 100.13))
    }

    func testAClosingLidDropsThePendingSkip() {
        var d = ReopenLockDecision()
        _ = d.lidOpened(externalDisplay: true, now: 100)
        d.lidClosed(armed: false)
        XCTAssertFalse(d.externalDisplayGone(lidOpen: true, now: 100.13))
    }

    func testASecondReopenReplacesThePendingSkip() {
        var d = ReopenLockDecision(graceSeconds: 2)
        _ = d.lidOpened(externalDisplay: true, now: 100)
        _ = d.lidOpened(externalDisplay: true, now: 105)
        XCTAssertTrue(d.externalDisplayGone(lidOpen: true, now: 105.13))
    }

    // MARK: a lid kept awake while closed

    /// The charger's arm ended behind the closed lid: the reopen still owes the lock.
    func testALidClosedWhileArmedOwesTheReopenLockAfterTheArmEnded() {
        var d = ReopenLockDecision()
        d.lidClosed(armed: true)
        XCTAssertTrue(d.heldClosed)
        XCTAssertTrue(d.lidOpened(externalDisplay: false, now: 100))
    }

    func testAnArmStartedBehindTheClosedLidOwesTheReopenLock() {
        var d = ReopenLockDecision()
        d.lidClosed(armed: false)
        XCTAssertFalse(d.heldClosed)
        d.armedWhileClosed()
        XCTAssertTrue(d.heldClosed)
    }

    func testALidClosedWithNothingArmedOwesNothing() {
        var d = ReopenLockDecision()
        d.lidClosed(armed: false)
        XCTAssertFalse(d.heldClosed)
    }

    func testTheReopenSettlesWhatTheCloseOwed() {
        var d = ReopenLockDecision()
        d.lidClosed(armed: true)
        _ = d.lidOpened(externalDisplay: false, now: 100)
        XCTAssertFalse(d.heldClosed)
    }

    /// The arm ended behind a lid closed on a dock that was then taken away: the list still showed the
    /// display at the reopen, and the late disconnect locks.
    func testAHeldReopenOnAStaleDisplayLocksWhenTheDisplayTurnsOutGone() {
        var d = ReopenLockDecision()
        d.lidClosed(armed: true)
        XCTAssertFalse(d.lidOpened(externalDisplay: true, now: 100))
        XCTAssertTrue(d.externalDisplayGone(lidOpen: true, now: 100.13))
    }
}
