import Foundation

/// Hermes's slice of the panel: the last fetched month-to-date usage summary
/// from `~/.hermes/state.db`. Deliberately timer-free — it rides
/// `UsageStore.refresh()`'s existing cadence (5–30 min polls, wake, unlock,
/// network recovery, manual refresh) via `kickRefresh()`, with a small
/// attempt floor so bursty kick sources never turn into extra polling.
@MainActor
final class HermesUsageStore: ObservableObject {
    static let shared = HermesUsageStore()

    @Published private(set) var snapshot: HermesBillingSnapshot?
    /// Non-nil while the latest fetch failed. Values in `snapshot` are the
    /// preserved last-good numbers in that case, same policy as UsageStore.
    @Published private(set) var errorCaption: String?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var loading = false

    private var lastAttempt: Date?
    private static let cacheKey = "HermesUsageStore.lastSnapshot.v1"
    private static let cacheMaxAge: TimeInterval = 24 * 60 * 60
    /// De-dupes kick bursts (poll + boundary + manual all landing close
    /// together); the real cadence stays whatever UsageStore runs.
    private static let minAttemptGap: TimeInterval = 120

    private struct CachedSnapshot: Codable {
        var snapshot: HermesBillingSnapshot
        var updatedAt: Date
    }

    private init() {
        guard !AppEnvironment.isDemo else { return }
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let cached = try? JSONDecoder().decode(CachedSnapshot.self, from: data),
              Date().timeIntervalSince(cached.updatedAt) <= Self.cacheMaxAge else { return }
        snapshot = cached.snapshot
        lastUpdated = cached.updatedAt
    }

    func kickRefresh() {
        guard !AppEnvironment.isDemo,
              ProviderVisibilityStore.shared.hermesPanelShown,
              !loading else { return }
        if let last = lastAttempt, Date().timeIntervalSince(last) < Self.minAttemptGap { return }
        lastAttempt = Date()
        loading = true
        Task { [weak self] in
            let outcome = await HermesUsageFetcher.fetch()
            self?.apply(outcome)
        }
    }

    private func apply(_ outcome: HermesUsageFetcher.Outcome) {
        loading = false
        switch outcome {
        case .success(let fresh):
            snapshot = fresh
            errorCaption = nil
            lastUpdated = Date()
            persist(fresh)
        case .failed(let message):
            // Keep the last good numbers; the caption admits staleness.
            errorCaption = message
        case .notInstalled:
            snapshot = nil
            errorCaption = nil
        }
    }

    private func persist(_ fresh: HermesBillingSnapshot) {
        let cached = CachedSnapshot(snapshot: fresh, updatedAt: Date())
        guard let data = try? JSONEncoder().encode(cached) else { return }
        UserDefaults.standard.set(data, forKey: Self.cacheKey)
    }
}
