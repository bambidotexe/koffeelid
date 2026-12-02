import Foundation

/// "Arm with the screen on while plugged in" (Settings › Arming › Charger). Plugging in sets the manual mode
/// to Armed + screen on when it is Off; unplugging puts it back to Off, but only while the charger still holds
/// it: once the user has chosen a mode, the mode is theirs. Only an event acts (a plug-in or unplug that has
/// settled, the launch, the switch), never the standing state, so an Off chosen while plugged in stays Off
/// until the next plug-in.
///
/// This decides when the power source counts and what it asks of the mode; the coordinator owns the mode and
/// knows whether the charger still holds it.
public struct ChargerArm: Equatable {
    /// How long a new power source has to hold before it counts: a connector that drops for a moment, or a
    /// dock that renegotiates its power, changes nothing.
    public static let settleSeconds: TimeInterval = 2

    public enum Action: Equatable { case arm, release }

    /// The power source that counts: true on the charger, false on battery, nil before the first reading.
    public private(set) var pluggedIn: Bool?
    /// A reading that differs from `pluggedIn`, and the uptime it started at.
    private var pending: Bool?
    private var pendingSince: TimeInterval = 0

    public init() {}

    /// When the pending change counts, if one is pending.
    public var deadline: TimeInterval? { pending == nil ? nil : pendingSince + Self.settleSeconds }

    /// A power-source reading; nil (macOS reported no battery) changes nothing. The first reading counts at
    /// once: at launch the Mac is already plugged in or not. A change counts once it has held `settleSeconds`
    /// (here or at `tick`); a reading back to the source that counts drops it. Returns the source when this
    /// reading made it count.
    public mutating func reading(_ state: BatteryState?, at now: TimeInterval) -> Bool? {
        guard let state else { return nil }
        let plugged = !state.onBattery
        guard let current = pluggedIn else { pluggedIn = plugged; return plugged }
        if plugged == current { pending = nil; return nil }
        if pending != plugged { pending = plugged; pendingSince = now }
        return tick(at: now)
    }

    /// The pending change counts if it has held long enough. Returns the source when it does.
    public mutating func tick(at now: TimeInterval) -> Bool? {
        guard let next = pending, let due = deadline, now >= due else { return nil }
        pluggedIn = next
        pending = nil
        return next
    }

    /// What a power source that counts, or the switch, asks of the manual mode. The charger arms only a Mac
    /// whose manual mode is Off, and releases only the mode it set itself.
    public static func action(pluggedIn: Bool, enabled: Bool, mode: ArmMode, chargerHoldsMode: Bool) -> Action? {
        if chargerHoldsMode { return pluggedIn && enabled ? nil : .release }
        return pluggedIn && enabled && mode == .off ? .arm : nil
    }
}
