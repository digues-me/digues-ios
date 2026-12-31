import Foundation

/// Tracks how long an attachment has remained in `DownloadState == "InProgress"` so bubbles can switch
/// from an active download indicator to "Waiting for attachment" when the sender's Post-Message hasn't arrived.
@MainActor
final class AttachmentDownloadWait {
    struct Key: Hashable {
        let accountId: Int
        let messageId: Int
    }

    static let shared = AttachmentDownloadWait()
    static let defaultThreshold: Duration = .seconds(15)
    private static let maxEntries = 64

    private var startedAt: [Key: ContinuousClock.Instant] = [:]
    private let threshold: Duration

    init(threshold: Duration = defaultThreshold) {
        self.threshold = threshold
    }

    /// Records when `messageId` was first seen in `InProgress` and returns how long remains before it is
    /// considered waiting on the sender (`.zero` once the threshold has elapsed).
    func remaining(
        accountId: Int,
        messageId: Int,
        now: ContinuousClock.Instant = .now
    ) -> Duration {
        let key = Key(accountId: accountId, messageId: messageId)
        let started: ContinuousClock.Instant
        if let existing = startedAt[key] {
            started = existing
        } else {
            if startedAt.count >= Self.maxEntries,
                let oldest = startedAt.min(by: { $0.value < $1.value })?.key
            {
                startedAt.removeValue(forKey: oldest)
            }
            startedAt[key] = now
            started = now
        }
        let elapsed = now - started
        return elapsed >= threshold ? .zero : (threshold - elapsed)
    }

    func isWaiting(
        accountId: Int,
        messageId: Int,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        let key = Key(accountId: accountId, messageId: messageId)
        guard let started = startedAt[key] else { return false }
        return (now - started) >= threshold
    }

    func clear(accountId: Int, messageId: Int) {
        startedAt.removeValue(forKey: Key(accountId: accountId, messageId: messageId))
    }

    func forget(accountId: Int) {
        startedAt = startedAt.filter { $0.key.accountId != accountId }
    }
}
