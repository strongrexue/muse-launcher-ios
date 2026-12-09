import Foundation

/// Per-account quota cache with refresh throttling: 30 minutes after a
/// success (UsageQuota.refreshInterval), 3 minutes after a failure
/// (UsageQuota.failureRetryInterval), so a transient page/network error
/// does not lock the quota out for half an hour. A failure keeps the last
/// successful snapshot on screen. In-memory only; the caller accesses it
/// on the main actor. Port of the friend's Windows UsageQuotaCache.cs.
final class UsageQuotaCache {
    private struct Entry {
        var snapshot: UsageQuotaSnapshot?
        var lastSuccessAt: Date?
        var lastFailureAt: Date?
    }

    private var entries: [UUID: Entry] = [:]

    func get(_ accountID: UUID) -> UsageQuotaSnapshot? {
        entries[accountID]?.snapshot
    }

    /// Never tried: refresh. Last outcome was a failure: retry after the
    /// failure interval. Last outcome was a success: refresh after the
    /// success interval. A success followed by a failure retries quickly,
    /// and is not held back by the old success time.
    func shouldRefresh(_ accountID: UUID, now: Date) -> Bool {
        guard let entry = entries[accountID] else { return true }
        if let failure = entry.lastFailureAt,
           entry.lastSuccessAt == nil || failure >= entry.lastSuccessAt! {
            return now.timeIntervalSince(failure) >= UsageQuota.failureRetryInterval
        }
        if let lastSuccess = entry.lastSuccessAt {
            return now.timeIntervalSince(lastSuccess) >= UsageQuota.refreshInterval
        }
        return true
    }

    func recordSuccess(_ accountID: UUID, snapshot: UsageQuotaSnapshot) {
        var entry = entries[accountID] ?? Entry()
        entry.snapshot = snapshot
        entry.lastSuccessAt = snapshot.fetchedAt
        entry.lastFailureAt = nil
        entries[accountID] = entry
    }

    /// A failure only records the failure time (short throttle); the old
    /// snapshot stays as-is.
    func recordFailure(_ accountID: UUID, now: Date) {
        var entry = entries[accountID] ?? Entry()
        entry.lastFailureAt = now
        entries[accountID] = entry
    }

    func remove(_ accountID: UUID) {
        entries.removeValue(forKey: accountID)
    }
}
