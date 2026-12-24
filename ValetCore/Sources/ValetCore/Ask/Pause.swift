import Foundation

extension SettingsStore {
    private static let pauseKey = "pause.until"

    /// When the user's pause of background tidying ends, or nil when not paused: nothing stored, an unreadable
    /// value, or an end that is not after `now`.
    public func pausedUntil(now: Date) throws -> Date? {
        guard let stored = try string(Self.pauseKey),
              let until = ISO8601DateFormatter().date(from: stored), until > now else { return nil }
        return until
    }

    /// Pauses background tidying until `until`.
    public func pause(until: Date) throws {
        try set(Self.pauseKey, ISO8601DateFormatter().string(from: until))
    }

    /// Ends a pause at once.
    public func resume() throws {
        try set(Self.pauseKey, nil)
    }
}
