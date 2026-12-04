import Foundation
import CoreGraphics
import KoffeeLidCore

final class LidReopenLockController {
    private typealias LockFn = @convention(c) () -> Int32
    private let lockFn: LockFn?
    private let policy: LidReopenLockRetryPolicy
    private var attempt = 0
    private var timer: Timer?
    /// Which lock the log lines name: `lid-open`, or `closed-lid` for an arm that ended behind the closed lid.
    private var label = "lid-open"
    var onLog: ((String) -> Void)?
    var onGaveUp: (() -> Void)?

    init(policy: LidReopenLockRetryPolicy = .init()) {
        self.policy = policy
        let h = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY)
        lockFn = h.flatMap { dlsym($0, "SACLockScreenImmediate") }.map { unsafeBitCast($0, to: LockFn.self) }
    }

    static var isScreenLocked: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    /// Locks the session and keeps asking until macOS reports it locked. A request is taken back only by
    /// the next one, never by the end of an arm.
    func requestLock(_ label: String = "lid-open") {
        cancel()
        self.label = label
        attempt = 0
        fire()
    }

    @discardableResult
    func cancel() -> Bool {
        let had = timer != nil
        timer?.invalidate()
        timer = nil
        return had
    }

    private func fire() {
        if Self.isScreenLocked { onLog?("\(label) lock confirmed"); return }
        if let f = lockFn {
            let r = f()
            onLog?(r == 0 ? "\(label) native Lock Screen requested through loginwindow" : "\(label) native Lock Screen request failed (\(r))")
        } else {
            onLog?("\(label) native Lock Screen request failed (login.framework symbol missing)")
        }
        guard let delay = policy.delay(forAttempt: attempt) else {
            onLog?("\(label) lock still unconfirmed; giving up"); onGaveUp?(); return
        }
        attempt += 1
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            if Self.isScreenLocked { self.onLog?("\(self.label) lock confirmed") } else { self.onLog?("\(self.label) lock still unconfirmed; retrying until macOS reports locked"); self.fire() }
        }
    }
}
