import Foundation

/// What a Mac must do when its arm ends with the lid closed: what it does without KoffeeLid, and locked.
///
/// A closed MacBook sleeps, unless macOS's closed-display mode keeps it running: an external display on AC
/// power. KoffeeLid clears the kernel's lid-sleep flag while its sleep lock still holds (the clear makes the
/// kernel evaluate the closed lid at once, and only the lock keeps that evaluation from sleeping a Mac in
/// closed-display mode), and nothing evaluates the lid again once the lock goes: left alone, the closed Mac
/// stays awake, unlocked, behind its lid. So the session is locked first, so that the lock does not depend on
/// the user's password delay after sleep, and then the sleep is asked for; the built-in panel stays dark until
/// the lid opens (`BrightnessRestore`).
///
/// Behind a closed lid the display list can still show a display that is gone (a dock unplugged), but a dock
/// takes its power with it: on battery there is no closed-display mode, whatever the list says.
public enum ClosedLidRelease: Equatable {
    /// The lid is open, or its state unknown: nothing to do.
    case nothing
    /// An external display on AC power: macOS keeps the Mac running on it, the built-in panel off.
    case closedDisplayMode
    /// Lock the session, keep the panel dark, sleep the Mac.
    case lockAndSleep

    /// How long the sleep waits for macOS to report the session locked before it goes ahead anyway.
    public static let lockWaitSeconds: TimeInterval = 2

    /// `battery`: the power reading; nil is no proof of AC power.
    public static func decide(lidClosed: Bool?, externalDisplay: Bool, battery: BatteryState?) -> ClosedLidRelease {
        guard lidClosed == true else { return .nothing }
        let onAC = battery.map { !$0.onBattery } ?? false
        return externalDisplay && onAC ? .closedDisplayMode : .lockAndSleep
    }
}
