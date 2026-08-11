import Foundation
import SQLite3

/// Reads Hermes's local usage ledger out of `~/.hermes/state.db` — the same
/// db Hermes itself writes. Hermes is a local agent, so this is pure file IO
/// (read-only; WAL allows concurrent readers) with no network and no auth,
/// mirroring `CursorLogReader`. We aggregate the current calendar month into
/// the three numbers Pt budgets around: tokens, estimated cost, and active
/// sessions.
enum HermesUsageFetcher {
    enum Outcome {
        case success(HermesBillingSnapshot)
        case failed(String)
        /// `~/.hermes/state.db` is absent — Hermes isn't installed / hasn't
        /// run on this machine.
        case notInstalled
    }

    private static let dbPath: String? = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".hermes/state.db").path
    }()

    static func fetch() async -> Outcome {
        guard let path = dbPath, FileManager.default.fileExists(atPath: path) else {
            return .notInstalled
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let db else {
            sqlite3_close(db)
            return .failed("cannot open hermes db")
        }
        defer { sqlite3_close(db) }

        let start = startOfMonthUnix()
        guard let agg = queryAggregate(db, startOfMonth: start),
              let perModel = queryPerModel(db, startOfMonth: start) else {
            return .failed("hermes db query failed")
        }

        // Blended cost: use Hermes's own estimate when it recorded one for a
        // model, otherwise fall back to approximate per-model NIM rates.
        let rawCost = perModel.reduce(0.0) { $0 + $1.dbCost }
        var computedCost = 0.0
        var topModel: String?
        var topTokens: Int64 = -1
        for row in perModel {
            computedCost += row.dbCost > 0
                ? row.dbCost
                : estimate(model: row.model, input: row.input, output: row.output,
                           cacheRead: row.cacheRead, cacheWrite: row.cacheWrite,
                           reasoning: row.reasoning)
            let volume = row.input + row.output + row.cacheRead + row.cacheWrite + row.reasoning
            if volume > topTokens { topTokens = volume; topModel = row.model }
        }

        let snapshot = HermesBillingSnapshot(
            monthToDateTokens: agg.tokens,
            monthToDateInputTokens: agg.input,
            monthToDateOutputTokens: agg.output,
            monthToDateCostUSD: computedCost,
            costIsEstimated: rawCost <= 0,
            activeSessions: agg.sessions,
            topModel: topModel,
            lastSeen: agg.lastSeen.map { Date(timeIntervalSince1970: $0) }
        )
        return .success(snapshot)
    }

    // Current calendar-month start as a Unix timestamp (seconds), matching
    // the db's last_seen/first_seen columns (epoch seconds stored as REAL).
    private static func startOfMonthUnix() -> Double {
        let cal = Calendar.current
        let now = Date()
        guard let start = cal.date(from: cal.dateComponents([.year, .month], from: now)) else {
            return now.addingTimeInterval(-30 * 86400).timeIntervalSince1970
        }
        return start.timeIntervalSince1970
    }

    private static func queryAggregate(_ db: OpaquePointer?, startOfMonth: Double)
        -> (tokens: Int64, input: Int64, output: Int64, sessions: Int, lastSeen: Double?)? {
        guard let db else { return nil }
        let sql = """
            SELECT
                COALESCE(SUM(input_tokens + output_tokens + cache_read_tokens + cache_write_tokens + reasoning_tokens), 0),
                COALESCE(SUM(input_tokens), 0),
                COALESCE(SUM(output_tokens), 0),
                COUNT(DISTINCT session_id),
                MAX(last_seen)
            FROM session_model_usage
            WHERE last_seen >= ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_double(stmt, 1, startOfMonth) == SQLITE_OK else { return nil }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let tokens = sqlite3_column_int64(stmt, 0)
        let input = sqlite3_column_int64(stmt, 1)
        let output = sqlite3_column_int64(stmt, 2)
        let sessions = Int(sqlite3_column_int64(stmt, 3))
        let lastSeen = sqlite3_column_double(stmt, 4)
        return (tokens, input, output, sessions, lastSeen > 0 ? lastSeen : nil)
    }

    private struct ModelRow {
        var model: String
        var input: Int64
        var output: Int64
        var cacheRead: Int64
        var cacheWrite: Int64
        var reasoning: Int64
        var dbCost: Double
    }

    private static func queryPerModel(_ db: OpaquePointer?, startOfMonth: Double) -> [ModelRow]? {
        guard let db else { return nil }
        let sql = """
            SELECT model,
                   COALESCE(SUM(input_tokens), 0),
                   COALESCE(SUM(output_tokens), 0),
                   COALESCE(SUM(cache_read_tokens), 0),
                   COALESCE(SUM(cache_write_tokens), 0),
                   COALESCE(SUM(reasoning_tokens), 0),
                   COALESCE(SUM(estimated_cost_usd), 0)
            FROM session_model_usage
            WHERE last_seen >= ?
            GROUP BY model
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_double(stmt, 1, startOfMonth) == SQLITE_OK else { return nil }
        var rows: [ModelRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let text = sqlite3_column_text(stmt, 0) else { continue }
            let model = String(cString: text)
            rows.append(ModelRow(
                model: model,
                input: sqlite3_column_int64(stmt, 1),
                output: sqlite3_column_int64(stmt, 2),
                cacheRead: sqlite3_column_int64(stmt, 3),
                cacheWrite: sqlite3_column_int64(stmt, 4),
                reasoning: sqlite3_column_int64(stmt, 5),
                dbCost: sqlite3_column_double(stmt, 6)
            ))
        }
        return rows
    }

    /// Approximate NIM list-price rates ($ per million tokens). Hermes's own
    /// cost column is empty unless Hermes has pricing configured, so this is
    /// the fallback used to estimate spend. Tune these to your actual NIM
    /// plan — they are educated guesses, not billed figures.
    private static let modelRates: [String: (input: Double, output: Double)] = [
        "nvidia/nemotron-3-ultra-550b-a55b": (4.00, 12.00),
        "nvidia/nemotron-3-super-120b-a12b": (0.80, 2.40),
        "nvidia/nemotron-3-nano-30b-a3b":    (0.20, 0.60),
        "nvidia/nemotron-nano-9b":           (0.05, 0.15),
    ]
    private static let defaultRate: (Double, Double) = (0.50, 1.50)

    private static func rate(for model: String) -> (input: Double, output: Double) {
        // Match on a model-name substring so minor tag suffixes still resolve.
        for (key, rate) in modelRates where model.contains(key) { return rate }
        return defaultRate
    }

    /// Rate-based estimate. Treats cache reads as ~10% of input (cheap cache
    /// hit), cache writes as input-priced, and reasoning as output-priced.
    private static func estimate(model: String,
                                 input: Int64, output: Int64,
                                 cacheRead: Int64, cacheWrite: Int64,
                                 reasoning: Int64) -> Double {
        let rate = rate(for: model)
        let billableInput = Double(input + cacheWrite) + 0.1 * Double(cacheRead)
        let billableOutput = Double(output + reasoning)
        return billableInput / 1_000_000 * rate.input
             + billableOutput / 1_000_000 * rate.output
    }
}
