import Foundation

/// The built-in panel's level while KoffeeLid keeps it dark behind a closed lid, kept on disk
/// (`display-brightness-recovery.json`) until it is back.
///
/// DisplayServices reports success for a level set on a display that is not there, and the built-in panel is
/// not there while the lid is closed on an external display (macOS's own closed-lid mode): a level set then is
/// lost, and the panel comes back dark when the lid opens. So the record stays until the online panel reads the
/// level back (`BrightnessRestore`), and a darkening that comes first keeps the level it holds.
public struct BrightnessRecovery: Codable, Equatable {
    public var displayID: UInt32
    public var brightness: Float
    /// Set once the session that darkened the panel is over and only the restore is left. Absent while the
    /// panel is dark on purpose, so a launch that finds a record without it knows the app died with the panel
    /// dark (`leftDark`).
    public var released: Bool?

    /// How far below the saved level a reading still counts as restored: auto-brightness moves it a little.
    public static let tolerance: Float = 0.05
    /// How long the panel has to hold the level before the restore counts: macOS sets the panel's own level,
    /// the dark one, as it brings the panel back.
    public static let confirmSeconds: TimeInterval = 1
    /// After a restore is asked for, how long the panel is looked at again on a timer; past that, only a
    /// display change looks again.
    public static let retrySeconds: TimeInterval = 10
    /// How often the panel is looked at during `retrySeconds`.
    public static let retryInterval: TimeInterval = 0.5

    public init(displayID: UInt32, brightness: Float, released: Bool? = nil) {
        self.displayID = displayID; self.brightness = brightness; self.released = released
    }

    /// The record a darkening writes. A panel still waiting for its restore reads dark: it keeps the level it
    /// had before the first darkening.
    public static func darkening(displayID: UInt32, current: Float, existing: BrightnessRecovery?) -> BrightnessRecovery {
        let level = existing.flatMap { $0.displayID == displayID ? $0.brightness : nil } ?? current
        return BrightnessRecovery(displayID: displayID, brightness: level)
    }

    /// Whether the panel, read at `reading` (nil: off or unreadable), shows the saved level.
    public func isRestored(reading: Float?) -> Bool {
        guard let reading else { return false }
        return reading >= brightness - Self.tolerance
    }

    /// Whether the record a launch finds (nil: none) means the app died with the panel dark. One it cannot
    /// read counts.
    public static func leftDark(_ data: Data?) -> Bool {
        guard let data else { return false }
        guard let record = try? JSONDecoder().decode(BrightnessRecovery.self, from: data) else { return true }
        return record.released != true
    }
}

/// One restore of the built-in panel: what to do at each look at it. The panel is never lit behind a closed
/// lid: with the lid closed the level waits for it to open, whatever the panel reads.
public struct BrightnessRestore: Equatable {
    public enum Step: Equatable {
        /// Look again later: the lid is closed, the panel is off, or it is holding the level for `confirmSeconds`.
        case wait
        /// The panel is on and not at the level: set it, then look again at once.
        case set
        /// The panel has held the level: the record can go.
        case done
    }

    private var holdingSince: TimeInterval?

    public init() {}

    /// `reading`: the online built-in panel's level, nil when it is off or unreadable. `lidClosed`: the lid is
    /// closed, or its state unknown.
    public mutating func look(reading: Float?, saved: BrightnessRecovery, lidClosed: Bool, now: TimeInterval) -> Step {
        guard !lidClosed, reading != nil else { holdingSince = nil; return .wait }
        guard saved.isRestored(reading: reading) else { holdingSince = nil; return .set }
        guard let since = holdingSince else { holdingSince = now; return .wait }
        return now - since >= BrightnessRecovery.confirmSeconds ? .done : .wait
    }
}
