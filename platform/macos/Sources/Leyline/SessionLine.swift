import AppKit

/// The session status line's words after the state (ADR 0033, section 3):
/// the time connected, the address, the route and the encryption.
enum SessionLine {
    /// How long a session has been connected.
    static func duration(since: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
        if minutes < 1 { return LS("under 1 min") }
        if minutes < 60 { return LSf("%lld min", Int64(minutes)) }
        return LSf("%lld h %lld min", Int64(minutes / 60), Int64(minutes % 60))
    }

    /// The core opens a session on a direct route only (it refuses every
    /// other), so that is the only route there is to name.
    static func text(connectedAt: Date?, address: String, encryption: String, now: Date = Date()) -> String {
        var parts: [String] = []
        if let connectedAt { parts.append(duration(since: connectedAt, now: now)) }
        parts += [address, LS("Direct"), encryption]
        return parts.joined(separator: " · ")
    }
}

/// Calls back every 30 seconds while a session is connected, so the time in
/// its line stays true.
@MainActor
final class SessionClock {
    private(set) var connectedAt: Date?
    private var timer: Timer?

    func update(connected: Bool, tick: @escaping @MainActor () -> Void) {
        guard connected != (connectedAt != nil) else { return }
        connectedAt = connected ? Date() : nil
        timer?.invalidate()
        timer = connected ? Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        } : nil
    }
}
