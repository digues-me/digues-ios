import Foundation

/// Metadata snapshot of a ubiquitous iCloud Drive file used to ignore redundant `NSMetadataQuery` updates
/// (such as upload progress or coordinated read access times) while still reconciling on real edits or deletion.
struct CloudFileSignature: Equatable, Sendable {
    let contentChangeDate: Date?
    let fileSize: Int64?
    let downloadStatus: String?

    /// Reads the first result's signature while pausing query updates.
    @MainActor static func read(from query: NSMetadataQuery) -> Self? {
        query.disableUpdates()
        defer { query.enableUpdates() }
        guard let item = query.results.first as? NSMetadataItem else { return nil }
        return Self(
            contentChangeDate: item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date,
            fileSize: (item.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber)?.int64Value,
            downloadStatus: item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
        )
    }

    /// Reconciles when a file appears, changes, or disappears (non-nil -> nil), or on bounded retries after a failed read.
    nonisolated static func shouldReconcile(
        previous: Self?,
        current: Self?,
        failedRetries: Int = 0,
        maxFailedRetries: Int = 2
    ) -> Bool {
        if previous == nil, current == nil { return false }
        if previous != current { return true }
        return failedRetries > 0 && failedRetries <= maxFailedRetries
    }
}
