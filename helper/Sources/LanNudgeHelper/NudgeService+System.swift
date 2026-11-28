import AppKit

// The Mac around the service: whether anyone can see an overlay, and its timers.
extension NudgeService {
    /// Not with Reduce Motion (as the app's overlay), nor while the screen is locked or the main display
    /// asleep: a window shaking with no Cubi to see is worse than none. Cubi answers those unavailable.
    static func mayShakeWindow() -> Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !isScreenAway()
    }

    /// The screen locked or the main display asleep: nobody to see an overlay.
    nonisolated static func isScreenAway() -> Bool {
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        return locked || CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    nonisolated static func sleepThen(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            work()
        }
    }
}
