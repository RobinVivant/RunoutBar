import Foundation
import SQLite3

/// Keeps Codex's saved thread index (`state_*.sqlite`) aligned with Runout Bar's managed
/// `runout_teamclaude` provider so existing `openai` threads use the pool when resumed,
/// and pooled threads remain resumable on `openai` after automatic pooling turns off.
/// Custom providers (such as `openrouter`) and rollout JSONL files are never modified.
enum CodexThreadProviderSync {
    static let openAIProvider = "openai"

    @discardableResult
    static func migrate(codexConfigFile: String, from oldProvider: String, to newProvider: String) -> Int {
        guard oldProvider != newProvider,
              isManagedProvider(oldProvider),
              isManagedProvider(newProvider) else { return 0 }
        let codexDir = URL(fileURLWithPath: codexConfigFile).deletingLastPathComponent()
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: codexDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var totalUpdated = 0
        for url in entries where isStateDatabase(url.lastPathComponent) {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            totalUpdated += migrateDatabase(at: url.path, from: oldProvider, to: newProvider)
        }
        return totalUpdated
    }

    static func isStateDatabase(_ fileName: String) -> Bool {
        fileName.range(of: #"^state_\d+\.sqlite$"#, options: .regularExpression) != nil
    }

    private static func isManagedProvider(_ provider: String) -> Bool {
        provider == openAIProvider || provider == CodexProviderSettings.providerID
    }

    private static func migrateDatabase(at path: String, from oldProvider: String, to newProvider: String) -> Int {
        guard needsMigration(at: path, oldProvider: oldProvider) else { return 0 }

        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return 0
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2_000)

        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else { return 0 }
        var statement: OpaquePointer?
        let sql = "UPDATE threads SET model_provider = ?1 WHERE model_provider = ?2;"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return 0
        }
        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, newProvider, -1, transient)
        sqlite3_bind_text(statement, 2, oldProvider, -1, transient)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return 0
        }
        let changed = Int(sqlite3_changes(db))
        guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return 0
        }
        return changed
    }

    /// Fast read-only probe so steady-state refreshes take no write lock when nothing needs updating.
    private static func needsMigration(at path: String, oldProvider: String) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return false
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        guard hasModelProviderColumn(db: db) else { return false }

        var statement: OpaquePointer?
        let sql = "SELECT 1 FROM threads WHERE model_provider = ?1 LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, oldProvider, -1, transient)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private static func hasModelProviderColumn(db: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(threads);", -1, &statement, nil) == SQLITE_OK,
              let statement else { return false }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let namePtr = sqlite3_column_text(statement, 1), String(cString: namePtr) == "model_provider" {
                return true
            }
        }
        return false
    }
}
