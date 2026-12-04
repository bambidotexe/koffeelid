import Foundation
import CoreGraphics
import KoffeeLidCore

final class InternalDisplayBrightnessController {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private let getBrightness: GetFn?
    private let setBrightness: SetFn?
    private let recoveryURL: URL
    var onLog: ((String) -> Void)?
    /// The lid read fresh (`AppleClamshellState`); nil when unreadable, which counts as closed.
    var isLidClosed: () -> Bool? = { nil }

    /// The restore in progress (`BrightnessRestore`), what asked for it, and until when the timer looks again.
    private var restore = BrightnessRestore()
    private var restoreReason = ""
    private var retryUntil: TimeInterval = 0
    private var retryTimer: Timer?
    private var waitLogged = false

    init(recoveryURL: URL = AppSupport.brightnessRecoveryURL) {
        self.recoveryURL = recoveryURL
        if let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) {
            getBrightness = dlsym(h, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetFn.self) }
            setBrightness = dlsym(h, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetFn.self) }
        } else { getBrightness = nil; setBrightness = nil }
    }

    /// The built-in panel, while macOS has it online: not while the lid is closed on an external display.
    private var builtInDisplay: CGDirectDisplayID? {
        var count: UInt32 = 0; var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        guard CGGetOnlineDisplayList(8, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    /// The online built-in panel's level; nil when it is off or unreadable.
    private func reading() -> Float? {
        guard let get = getBrightness, let id = builtInDisplay else { return nil }
        var level: Float = 0
        return get(id, &level) == 0 ? level : nil
    }

    private var record: BrightnessRecovery? {
        (try? Data(contentsOf: recoveryURL)).flatMap { try? JSONDecoder().decode(BrightnessRecovery.self, from: $0) }
    }

    private func write(_ record: BrightnessRecovery) throws {
        try FileManager.default.createDirectory(at: recoveryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: recoveryURL, options: .atomic)
    }

    func darken() -> Bool {
        guard let get = getBrightness, let set = setBrightness else { onLog?("DisplayServices brightness symbols unavailable; panel was not darkened"); return false }
        guard let id = builtInDisplay else { onLog?("built-in display brightness unavailable; panel was not darkened"); return false }
        var current: Float = 0
        guard get(id, &current) == 0 else { onLog?("built-in display brightness unavailable; panel was not darkened"); return false }
        // The panel is dark on purpose again: a restore still pending stops, and its level is the one kept.
        stopRetrying()
        do { try write(BrightnessRecovery.darkening(displayID: id, current: current, existing: record)) }
        catch { onLog?("could not persist brightness recovery; refusing to darken"); return false }
        guard set(id, 0) == 0 else { onLog?("built-in display brightness set FAILED"); return false }
        var check: Float = 1
        guard get(id, &check) == 0, check <= 0.01 else { onLog?("built-in display brightness-zero verification FAILED"); return false }
        onLog?("built-in display brightness set to zero")
        return true
    }

    /// The panel no longer has to be dark (`reason`: the lid opened, the arm ended, quit, launch): put the saved
    /// level back, once the lid is open. The record is marked released at once, so a launch after a quit that
    /// came first does not read it as a panel left dark; it goes only once the panel has held the level
    /// (`BrightnessRestore`). Behind a closed lid nothing is set: the lid opening asks again.
    func restoreIfNeeded(reason: String) {
        guard var saved = record else { return }
        if saved.released != true {
            saved.released = true
            do { try write(saved) } catch { onLog?("could not mark the brightness recovery released (\(reason))") }
        }
        restore = BrightnessRestore()
        restoreReason = reason
        waitLogged = false
        retryUntil = ProcessInfo.processInfo.systemUptime + BrightnessRecovery.retrySeconds
        look()
    }

    /// The displays changed: the built-in panel may be back, as when the lid opens on an external display.
    func displaysChanged() {
        guard record?.released == true else { return }
        retryUntil = max(retryUntil, ProcessInfo.processInfo.systemUptime + BrightnessRecovery.retrySeconds)
        look()
    }

    private func look() {
        stopRetrying()
        guard let saved = record, saved.released == true else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let lidClosed = isLidClosed() ?? true
        var step = restore.look(reading: reading(), saved: saved, lidClosed: lidClosed, now: now)
        if step == .set, let set = setBrightness, let id = builtInDisplay {
            _ = set(id, saved.brightness)   // its result proves nothing: only reading the level back does
            step = restore.look(reading: reading(), saved: saved, lidClosed: isLidClosed() ?? true, now: now)
        }
        if step == .done {
            try? FileManager.default.removeItem(at: recoveryURL)
            onLog?("built-in display brightness restored (\(restoreReason))")
            return
        }
        if lidClosed {
            if !waitLogged { waitLogged = true; onLog?("built-in display brightness restore waiting: the lid is closed (\(restoreReason))") }
            return   // the lid opening asks again
        }
        if builtInDisplay == nil, !waitLogged {
            waitLogged = true
            onLog?("built-in display brightness restore waiting: the panel is off (\(restoreReason))")
        }
        guard now < retryUntil else {
            onLog?("built-in display brightness restore pending until the displays change (\(restoreReason))")
            return
        }
        let t = Timer(timeInterval: BrightnessRecovery.retryInterval, repeats: false) { [weak self] _ in self?.look() }
        RunLoop.main.add(t, forMode: .common)   // a menu held open does not stop it
        retryTimer = t
    }

    private func stopRetrying() { retryTimer?.invalidate(); retryTimer = nil }

    static func displaySleepNow(onLog: ((String) -> Void)?) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["displaysleepnow"]
        do { try p.run(); p.waitUntilExit(); onLog?("pmset displaysleepnow exited \(p.terminationStatus)") }
        catch { onLog?("pmset displaysleepnow failed to launch (\(error.localizedDescription))") }
    }
}
