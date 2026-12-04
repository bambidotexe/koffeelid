import Foundation

/// When the lid-close sound plays again with the lid already closed: the armed Mac is being taken off the
/// desk, the charger unplugged or the displays changed, and nobody sees it. The sound is the reminder that
/// it stays awake before it goes in a bag.
///
/// While the lid is closed macOS does not remove a disconnected display from the display list until the lid
/// opens, but it does post screen-parameter changes, and they are what counts here, whatever the list says.
/// A dock unplugged with its displays and its charger sends a burst of them within about a second: a trigger
/// waits `holdSeconds`, the others of the burst fold into it, and after a sound every trigger is ignored for
/// `quietSeconds`, the lid-close sound included.
///
/// The sound says the Mac stays awake, so it plays only if the Mac is still armed once the power has settled:
/// an unplug that ends the arm (the charger's own mode released, the low-battery rail) says nothing, nor does a
/// charger back before the hold is over. The dock's displays go about a second before its power, and the
/// charger's unplug counts only after its own settle (`ChargerArm.settleSeconds`): a power change still settling
/// holds the sound until it counts.
public struct ClosedLidReminder {
    public enum Trigger: String { case chargerUnplugged = "charger unplugged", displaysChanged = "displays changed" }

    /// The two switches of Settings › Sound.
    public struct Switches: Equatable {
        public var chargerUnplugged: Bool
        public var displaysChanged: Bool
        public init(chargerUnplugged: Bool, displaysChanged: Bool) {
            self.chargerUnplugged = chargerUnplugged; self.displaysChanged = displaysChanged
        }
        func allows(_ t: Trigger) -> Bool { t == .chargerUnplugged ? chargerUnplugged : displaysChanged }
    }

    /// After any sound, how long every trigger is ignored.
    public static let quietSeconds: TimeInterval = 5
    /// After the lid closes, how long display changes are the close itself (the displays rearrange when the
    /// lid shuts on an external display) and not an unplug.
    public static let lidCloseSettleSeconds: TimeInterval = 5
    /// How long a trigger waits before the sound is decided: long enough for a dock's power to follow its
    /// displays (measured about 1 s behind them).
    public static let holdSeconds: TimeInterval = 2

    /// Why a pending sound stayed silent.
    public enum Silence: String { case notArmed = "the Mac does not stay armed", lidOpen = "the lid opened", chargerBack = "the charger came back" }

    /// What a pending sound does now.
    public enum Verdict: Equatable {
        case nothing
        case wait(until: TimeInterval)
        case play(Trigger)
        case silent(Trigger, Silence)
    }

    private var lastSound: TimeInterval?
    private var lidClosedAt: TimeInterval?
    private var wasOnBattery: Bool?
    private var pending: (trigger: Trigger, since: TimeInterval)?

    public init() {}

    /// Every power-source reading, armed or not. True on the one that turns the charger into the battery;
    /// a missing reading forgets the previous state.
    public mutating func powerSource(_ state: BatteryState?) -> Bool {
        defer { wasOnBattery = state?.onBattery }
        return wasOnBattery == false && state?.onBattery == true
    }

    /// A new close starts afresh: a sound pending from the previous one is dropped.
    public mutating func lidClosed(now: TimeInterval) { lidClosedAt = now; pending = nil }

    /// The lid-close sound played: it says what a pending sound would have.
    public mutating func soundPlayed(now: TimeInterval) { lastSound = now; pending = nil }

    /// A trigger. True when it starts a pending sound, to be decided (`decide`) at `holdSeconds`; one that
    /// comes while a sound is pending folds into it.
    public mutating func request(_ trigger: Trigger, armed: Bool, lidClosed: Bool, switches: Switches, now: TimeInterval) -> Bool {
        guard pending == nil, armed, lidClosed, switches.allows(trigger) else { return false }
        if let last = lastSound, now - last < Self.quietSeconds { return false }
        if trigger == .displaysChanged, let closed = lidClosedAt, now - closed < Self.lidCloseSettleSeconds { return false }
        pending = (trigger, now)
        return true
    }

    /// The pending sound at `now`. It waits for `holdSeconds` and for a power change still settling
    /// (`powerSettlesAt`, the charger's deadline) to count; then it plays, which starts the quiet window, if the
    /// Mac is still armed with the lid closed and, for an unplug, still on battery.
    public mutating func decide(armed: Bool, lidClosed: Bool, powerSettlesAt: TimeInterval?, now: TimeInterval) -> Verdict {
        guard let p = pending else { return .nothing }
        let due = max(p.since + Self.holdSeconds, powerSettlesAt ?? 0)
        if now < due { return .wait(until: due) }
        pending = nil
        if !lidClosed { return .silent(p.trigger, .lidOpen) }
        if !armed { return .silent(p.trigger, .notArmed) }
        if p.trigger == .chargerUnplugged, wasOnBattery != true { return .silent(p.trigger, .chargerBack) }
        lastSound = now
        return .play(p.trigger)
    }
}
