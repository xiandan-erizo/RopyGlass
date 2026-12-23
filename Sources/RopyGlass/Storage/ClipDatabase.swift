import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct SearchCriteria: Equatable {
    var query: String = ""
    var filter: ClipFilter = .all
    var favoritesOnly: Bool = false
    var caseSensitive: Bool = false
    var wholeWord: Bool = false
    var limit: Int = 200
}

struct NewClipPayload {
    let contentHash: String
    let kind: ClipKind
    let plainText: String
    let previewSnippet: String
    let byteSize: Int64
    let sourceAppBundleID: String?
    let sourceAppName: String?
    let sidecarFilename: String?
    let rtfSidecarFilename: String?
    let filePaths: [String]
    let colorHex: String?
    let imageWidth: Int
    let imageHeight: Int
}

final class ClipDatabase {
    let rootDirectory: URL
    let sidecarDirectory: URL
    private var db: OpaquePointer?

    init(customDirectory: URL? = nil) throws {
        let base: URL
        if let customDirectory {
            base = customDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            base = appSupport.appendingPathComponent("RopyGlass", isDirectory: true)
        }
        self.rootDirectory = base
        self.sidecarDirectory = base.appendingPathComponent("Payloads", isDirectory: true)

        try FileManager.default.createDirectory(at: sidecarDirectory, withIntermediateDirectories: true)
        let dbPath = base.appendingPathComponent("history.sqlite3").path

        if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            throw NSError(domain: "ClipDatabase", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法打开 SQLite 数据库"])
        }
        try configureSchema()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    func sidecarURL(for filename: String) -> URL {
        sidecarDirectory.appendingPathComponent(filename)
    }

    private func configureSchema() throws {
        try exec("PRAGMA journal_mode = WAL;")
        try exec("PRAGMA synchronous = NORMAL;")
        try exec("PRAGMA foreign_keys = ON;")

        try exec("""
        CREATE TABLE IF NOT EXISTS clips (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            content_hash TEXT NOT NULL UNIQUE,
            kind TEXT NOT NULL,
            plain_text TEXT NOT NULL,
            preview_snippet TEXT NOT NULL,
            byte_size INTEGER NOT NULL DEFAULT 0,
            source_bundle_id TEXT,
            source_app_name TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            is_favorite INTEGER NOT NULL DEFAULT 0,
            ocr_text TEXT,
            sidecar_file TEXT,
            rtf_sidecar_file TEXT,
            file_paths_json TEXT,
            color_hex TEXT,
            image_width INTEGER NOT NULL DEFAULT 0,
            image_height INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            last_copied_at REAL NOT NULL,
            copy_count INTEGER NOT NULL DEFAULT 1
        );
        CREATE INDEX IF NOT EXISTS idx_clips_order ON clips(is_pinned DESC, last_copied_at DESC, id DESC);
        DROP TRIGGER IF EXISTS clips_ai;
        DROP TRIGGER IF EXISTS clips_ad;
        DROP TRIGGER IF EXISTS clips_au;
        DROP TABLE IF EXISTS clips_fts;
        """)
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(errMsg)
            throw NSError(domain: "ClipDatabase", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    /// Upsert by content_hash: deduplicates identical copies and refreshes recency.
    @discardableResult
    func upsert(_ payload: NewClipPayload, maxRegularRecords: Int) throws -> (id: Int64, inserted: Bool) {
        let now = Date().timeIntervalSince1970

        // Check existing record by content_hash
        var checkStmt: OpaquePointer?
        defer { sqlite3_finalize(checkStmt) }
        if sqlite3_prepare_v2(db, "SELECT id FROM clips WHERE content_hash = ?1 LIMIT 1;", -1, &checkStmt, nil) == SQLITE_OK {
            bindText(checkStmt, index: 1, value: payload.contentHash)
            if sqlite3_step(checkStmt) == SQLITE_ROW {
                let existingID = sqlite3_column_int64(checkStmt, 0)
                var updateStmt: OpaquePointer?
                defer { sqlite3_finalize(updateStmt) }
                let updateSQL = "UPDATE clips SET last_copied_at = ?1, copy_count = copy_count + 1 WHERE id = ?2;"
                if sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK {
                    sqlite3_bind_double(updateStmt, 1, now)
                    sqlite3_bind_int64(updateStmt, 2, existingID)
                    _ = sqlite3_step(updateStmt)
                }
                return (existingID, false)
            }
        }

        let filesJSON: String?
        if payload.filePaths.isEmpty {
            filesJSON = nil
        } else if let encoded = try? JSONEncoder().encode(payload.filePaths) {
            filesJSON = String(data: encoded, encoding: .utf8)
        } else {
            filesJSON = nil
        }

        let insertSQL = """
        INSERT INTO clips (
            content_hash, kind, plain_text, preview_snippet, byte_size,
            source_bundle_id, source_app_name, sidecar_file, rtf_sidecar_file,
            file_paths_json, color_hex, image_width, image_height, created_at, last_copied_at
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15);
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK else {
            throw NSError(domain: "ClipDatabase", code: 3, userInfo: [NSLocalizedDescriptionKey: "Insert prepare failed"])
        }

        bindText(stmt, index: 1, value: payload.contentHash)
        bindText(stmt, index: 2, value: payload.kind.rawValue)
        bindText(stmt, index: 3, value: payload.plainText)
        bindText(stmt, index: 4, value: payload.previewSnippet)
        sqlite3_bind_int64(stmt, 5, payload.byteSize)
        bindOptionalText(stmt, index: 6, value: payload.sourceAppBundleID)
        bindOptionalText(stmt, index: 7, value: payload.sourceAppName)
        bindOptionalText(stmt, index: 8, value: payload.sidecarFilename)
        bindOptionalText(stmt, index: 9, value: payload.rtfSidecarFilename)
        bindOptionalText(stmt, index: 10, value: filesJSON)
        bindOptionalText(stmt, index: 11, value: payload.colorHex)
        sqlite3_bind_int(stmt, 12, Int32(payload.imageWidth))
        sqlite3_bind_int(stmt, 13, Int32(payload.imageHeight))
        sqlite3_bind_double(stmt, 14, now)
        sqlite3_bind_double(stmt, 15, now)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "ClipDatabase", code: 4, userInfo: [NSLocalizedDescriptionKey: "Insert step failed"])
        }
        let rowID = sqlite3_last_insert_rowid(db)
        trimOverflow(maxRegularRecords: maxRegularRecords)
        return (rowID, true)
    }

    func updateOCRText(clipID: Int64, ocrText: String) {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "UPDATE clips SET ocr_text = ?1 WHERE id = ?2;", -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: ocrText)
            sqlite3_bind_int64(stmt, 2, clipID)
            _ = sqlite3_step(stmt)
        }
    }

    func updateEditedText(clipID: Int64, newText: String) {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        let newHash = ClipClassifier.sha256Hex(newText)
        let snippet = ClipClassifier.makeSnippet(newText)
        let bytes = Int64(newText.utf8.count)
        let colorMatch = ClipClassifier.parseColorHex(trimmed)
        let newKind: ClipKind
        if colorMatch != nil {
            newKind = .color
        } else if ClipClassifier.looksLikeCode(newText) {
            newKind = .code
        } else {
            newKind = .text
        }

        // Remove any other clip sharing the edited content hash to avoid a UNIQUE constraint failure.
        var dupStmt: OpaquePointer?
        defer { sqlite3_finalize(dupStmt) }
        if sqlite3_prepare_v2(db, "SELECT id FROM clips WHERE content_hash = ?1 AND id != ?2 LIMIT 1;", -1, &dupStmt, nil) == SQLITE_OK {
            bindText(dupStmt, index: 1, value: newHash)
            sqlite3_bind_int64(dupStmt, 2, clipID)
            if sqlite3_step(dupStmt) == SQLITE_ROW {
                deleteClip(clipID: sqlite3_column_int64(dupStmt, 0))
            }
        }

        // Drop stale RTF sidecar so edited plain text is not shadowed by old rich text on paste.
        let staleSidecars = fetchSidecarFiles(whereClause: "WHERE id = \(clipID)")

        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
        UPDATE clips
        SET plain_text = ?1, preview_snippet = ?2, byte_size = ?3, content_hash = ?4,
            kind = ?5, color_hex = ?6, rtf_sidecar_file = NULL
        WHERE id = ?7;
        """
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: newText)
            bindText(stmt, index: 2, value: snippet)
            sqlite3_bind_int64(stmt, 3, bytes)
            bindText(stmt, index: 4, value: newHash)
            bindText(stmt, index: 5, value: newKind.rawValue)
            bindOptionalText(stmt, index: 6, value: colorMatch?.hex)
            sqlite3_bind_int64(stmt, 7, clipID)
            _ = sqlite3_step(stmt)
        }
        if !staleSidecars.isEmpty {
            removeSidecarFiles(staleSidecars)
        }
    }

    func setPinned(clipID: Int64, pinned: Bool) {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "UPDATE clips SET is_pinned = ?1 WHERE id = ?2;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int(stmt, 1, pinned ? 1 : 0)
            sqlite3_bind_int64(stmt, 2, clipID)
            _ = sqlite3_step(stmt)
        }
    }

    func setFavorite(clipID: Int64, favorite: Bool) {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "UPDATE clips SET is_favorite = ?1 WHERE id = ?2;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int(stmt, 1, favorite ? 1 : 0)
            sqlite3_bind_int64(stmt, 2, clipID)
            _ = sqlite3_step(stmt)
        }
    }

    func deleteClip(clipID: Int64) {
        let sidecars = fetchSidecarFiles(whereClause: "WHERE id = \(clipID)")
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "DELETE FROM clips WHERE id = ?1;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, clipID)
            _ = sqlite3_step(stmt)
        }
        removeSidecarFiles(sidecars)
    }

    func clearAllHistory() {
        let sidecars = fetchSidecarFiles(whereClause: "")
        try? exec("DELETE FROM clips;")
        removeSidecarFiles(sidecars)
    }

    func clearRegularHistory() {
        let sidecars = fetchSidecarFiles(whereClause: "WHERE is_pinned = 0 AND is_favorite = 0")
        try? exec("DELETE FROM clips WHERE is_pinned = 0 AND is_favorite = 0;")
        removeSidecarFiles(sidecars)
    }

    func trimOverflow(maxRegularRecords: Int) {
        let cap = max(20, maxRegularRecords)
        guard countRegularRecords() > cap else { return }
        let whereOverflow = """
        WHERE is_pinned = 0 AND is_favorite = 0 AND id NOT IN (
            SELECT id FROM clips WHERE is_pinned = 0 AND is_favorite = 0
            ORDER BY last_copied_at DESC, id DESC LIMIT \(cap)
        )
        """
        let sidecars = fetchSidecarFiles(whereClause: whereOverflow)
        try? exec("DELETE FROM clips " + whereOverflow + ";")
        removeSidecarFiles(sidecars)
    }

    private func countRegularRecords() -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM clips WHERE is_pinned = 0 AND is_favorite = 0;", -1, &stmt, nil) == SQLITE_OK,
           sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int64(stmt, 0))
        }
        return 0
    }

    func fetchClips(_ criteria: SearchCriteria) -> [ClipItem] {
        var clauses: [String] = []
        switch criteria.filter {
        case .all:
            break
        case .text:
            clauses.append("kind IN ('text', 'richText', 'code', 'color')")
        case .image:
            clauses.append("kind = 'image'")
        case .file:
            clauses.append("kind = 'file'")
        }
        if criteria.favoritesOnly {
            clauses.append("is_favorite = 1")
        }

        let trimmedQuery = criteria.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            clauses.append("(INSTR(LOWER(plain_text), LOWER(?1)) > 0 OR INSTR(LOWER(COALESCE(ocr_text, '')), LOWER(?1)) > 0 OR INSTR(LOWER(COALESCE(source_app_name, '')), LOWER(?1)) > 0)")
        }

        let whereSQL = clauses.isEmpty ? "" : ("WHERE " + clauses.joined(separator: " AND "))
        // Read only bounded preview_snippet + up to 4096 chars of plain_text for list cards so multi-MB text never bloats list queries!
        let sql = """
        SELECT
            id, content_hash, kind, SUBSTR(plain_text, 1, 4096), preview_snippet, byte_size,
            source_bundle_id, source_app_name, is_pinned, is_favorite, ocr_text,
            sidecar_file, rtf_sidecar_file, file_paths_json, color_hex,
            image_width, image_height, created_at, last_copied_at, copy_count
        FROM clips
        \(whereSQL)
        ORDER BY is_pinned DESC, last_copied_at DESC, id DESC
        LIMIT \(max(50, criteria.limit * 2));
        """

        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        if !trimmedQuery.isEmpty {
            bindText(stmt, index: 1, value: trimmedQuery)
        }

        var items: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let item = readRow(stmt)
            if !trimmedQuery.isEmpty && (criteria.caseSensitive || criteria.wholeWord) {
                if !matchesRefinedQuery(item: item, query: trimmedQuery, caseSensitive: criteria.caseSensitive, wholeWord: criteria.wholeWord) {
                    continue
                }
            }
            items.append(item)
            if items.count >= criteria.limit { break }
        }
        return items
    }

    /// Fetch the full plain_text only when pasting or bounded-slicing a specific record.
    func fetchFullPlainText(clipID: Int64) -> String? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "SELECT plain_text FROM clips WHERE id = ?1 LIMIT 1;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, clipID)
            if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) {
                return String(cString: ptr)
            }
        }
        return nil
    }

    /// Read a bounded UTF-8 byte slice directly from SQLite via SUBSTR/CAST without loading 64 MiB into Swift UI memory.
    func fetchPlainTextByteWindow(clipID: Int64, offsetBytes: Int, maxBytes: Int) -> Data? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT SUBSTR(CAST(plain_text AS BLOB), ?1, ?2) FROM clips WHERE id = ?3 LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        // SQLite SUBSTR is 1-indexed
        sqlite3_bind_int64(stmt, 1, Int64(offsetBytes + 1))
        sqlite3_bind_int64(stmt, 2, Int64(maxBytes))
        sqlite3_bind_int64(stmt, 3, clipID)
        if sqlite3_step(stmt) == SQLITE_ROW {
            let count = Int(sqlite3_column_bytes(stmt, 0))
            if count <= 0 { return Data() }
            if let raw = sqlite3_column_blob(stmt, 0) {
                return Data(bytes: raw, count: count)
            }
        }
        return nil
    }

    private func matchesRefinedQuery(item: ClipItem, query: String, caseSensitive: Bool, wholeWord: Bool) -> Bool {
        let textToSearch: String
        if item.byteSize > 4096, let full = fetchFullPlainText(clipID: item.id) {
            textToSearch = full
        } else {
            textToSearch = item.plainText
        }
        let haystack = [textToSearch, item.ocrText ?? "", item.sourceAppName ?? ""].joined(separator: "\n")
        if wholeWord {
            let escaped = NSRegularExpression.escapedPattern(for: query)
            let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: "(?:^|[^\\p{L}\\p{N}_])(\(escaped))(?=$|[^\\p{L}\\p{N}_])", options: options) else {
                return false
            }
            let range = NSRange(haystack.startIndex..<haystack.endIndex, in: haystack)
            return regex.firstMatch(in: haystack, options: [], range: range) != nil
        }
        if caseSensitive {
            return haystack.contains(query)
        }
        return haystack.localizedCaseInsensitiveContains(query)
    }

    private func readRow(_ stmt: OpaquePointer?) -> ClipItem {
        let id = sqlite3_column_int64(stmt, 0)
        let hash = columnString(stmt, 1) ?? ""
        let kind = ClipKind(rawValue: columnString(stmt, 2) ?? "text") ?? .text
        let plain = columnString(stmt, 3) ?? ""
        let snippet = columnString(stmt, 4) ?? ""
        let bytes = sqlite3_column_int64(stmt, 5)
        let bundleID = columnString(stmt, 6)
        let appName = columnString(stmt, 7)
        let pinned = sqlite3_column_int(stmt, 8) != 0
        let fav = sqlite3_column_int(stmt, 9) != 0
        let ocr = columnString(stmt, 10)
        let sidecar = columnString(stmt, 11)
        let rtfSidecar = columnString(stmt, 12)
        let filesJSON = columnString(stmt, 13)
        let colorHex = columnString(stmt, 14)
        let imgW = Int(sqlite3_column_int(stmt, 15))
        let imgH = Int(sqlite3_column_int(stmt, 16))
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 17))
        let lastCopied = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 18))
        let copyCount = Int(sqlite3_column_int(stmt, 19))

        let filePaths: [String]
        if let filesJSON, let data = filesJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            filePaths = decoded
        } else {
            filePaths = []
        }

        return ClipItem(
            id: id,
            contentHash: hash,
            kind: kind,
            plainText: plain,
            previewSnippet: snippet,
            byteSize: bytes,
            sourceAppBundleID: bundleID,
            sourceAppName: appName,
            isPinned: pinned,
            isFavorite: fav,
            ocrText: ocr,
            sidecarFilename: sidecar,
            rtfSidecarFilename: rtfSidecar,
            filePaths: filePaths,
            colorHex: colorHex,
            imageWidth: imgW,
            imageHeight: imgH,
            createdAt: createdAt,
            lastCopiedAt: lastCopied,
            copyCount: copyCount
        )
    }

    private func fetchSidecarFiles(whereClause: String) -> [String] {
        var result: [String] = []
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT sidecar_file, rtf_sidecar_file FROM clips \(whereClause);"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let s1 = columnString(stmt, 0) { result.append(s1) }
                if let s2 = columnString(stmt, 1) { result.append(s2) }
            }
        }
        return result
    }

    private func removeSidecarFiles(_ names: [String]) {
        for name in names {
            let url = sidecarURL(for: name)
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, (value as NSString).utf8String, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnString(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }
}
