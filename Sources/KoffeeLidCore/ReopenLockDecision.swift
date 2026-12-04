import Foundation

/// Whether reopening the lid must lock the screen.
///
/// A lid that KoffeeLid kept awake while closed locks when it opens, whether or not the arm still stands by
/// then: an arm that ended behind the closed lid (the charger unplugged, the work finished, a rail) leaves a
/// session that nobody saw lock, so the reopen owes the lock all the same (`heldClosed`). A lid that closed
/// and opened with nothing armed is an ordinary Mac's and owes nothing.
///
/// While an external display is connected macOS runs its own clamshell mode and the session stayed
/// visible on that display the whole time, so the reopen does not lock (`DisplayTopology.standsBy`).
/// The catch (charger-fed display, unplugged in clamshell): macOS posts no screen-parameters change
/// while the lid is closed and no display is left to reconfigure — the disconnect lands ~130 ms
/// *after* the lid-open notification. The decision taken at the lid-open
/// instant is therefore one event out of date, and the session that had been sitting behind a closed
/// lid with no display at all reopened unlocked.
///
/// So a skipped lock stays pending for `graceSeconds`: a disconnect arriving inside that window, with
/// the lid open, locks after all, armed or not. Unplugging a display later, on a lid that has been open for
/// a while, is an ordinary act and must not lock.
public struct ReopenLockDecision {
    /// How long a skipped reopen lock stays open to a late topology change. The measured gap is ~130 ms.
    public var graceSeconds: TimeInterval
    private var skippedAt: TimeInterval?
    private var held = false

    public init(graceSeconds: TimeInterval = 2) { self.graceSeconds = graceSeconds }

    /// Whether the lid, closed now, was kept awake by an arm at some point since it closed: its reopen
    /// locks even if nothing is armed any more.
    public var heldClosed: Bool { held }

    /// The lid closed. A skipped reopen lock is over. `armed`: KoffeeLid keeps the Mac awake behind it.
    public mutating func lidClosed(armed: Bool) {
        skippedAt = nil
        held = armed
    }

    /// An arm started with the lid already closed.
    public mutating func armedWhileClosed() { held = true }

    /// The lid opened on a lid that is armed or `heldClosed`. Returns true to lock now; a lock skipped for
    /// an external display stays pending.
    public mutating func lidOpened(externalDisplay: Bool, now: TimeInterval) -> Bool {
        held = false
        skippedAt = externalDisplay ? now : nil
        return !externalDisplay
    }

    /// The external display turned out to be gone. Returns true to honour the reopen lock that was skipped.
    public mutating func externalDisplayGone(lidOpen: Bool, now: TimeInterval) -> Bool {
        guard lidOpen, let at = skippedAt, now - at <= graceSeconds else { return false }
        skippedAt = nil
        return true
    }
}
