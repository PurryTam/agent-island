import Foundation

/// What AgentIsland renders for Hermes: a month-to-date usage summary read
/// straight from Hermes's local `state.db` (no network, no auth). Hermes is a
/// local agent, so there is no "percent of quota" — instead we surface the
/// three numbers Pt budgets around: total tokens spent this month, the
/// estimated spend, and how many sessions were active. Codable so last-good
/// values survive a relaunch via the UserDefaults cache.
struct HermesBillingSnapshot: Codable, Equatable {
    /// Total tokens (input + output + cache read/write + reasoning) summed
    /// over rows whose last_seen falls in the current calendar month.
    var monthToDateTokens: Int64
    var monthToDateInputTokens: Int64
    var monthToDateOutputTokens: Int64
    /// Estimated USD spend this month. Sourced from Hermes's own
    /// `estimated_cost_usd` column when Hermes has priced a session; otherwise
    /// derived from approximate per-model NIM rates (see `HermesUsageFetcher`).
    var monthToDateCostUSD: Double
    /// True when the cost figure is a rate-based estimate rather than a value
    /// Hermes itself recorded.
    var costIsEstimated: Bool
    /// Distinct sessions touched this month.
    var activeSessions: Int
    /// Highest-traffic model this month (by token volume), for the caption.
    var topModel: String?
    /// Most recent activity timestamp seen this month.
    var lastSeen: Date?
}
