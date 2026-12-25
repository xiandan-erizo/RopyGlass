import Foundation
import SQLite3

struct NewClipPayload {
    let contentHash: String
    let kind: ClipKind
    let plainText: String
    let previewSnippet: String
    let byteSize: Int64
    var sourceAppBundleID: String?
    var sourceAppName: String?
    var filePaths: [String] = []
    var colorHex: String?
    var imageWidth = 0
    var imageHeight = 0
    var imageData: Data?
    var rtfData: Data?
}

enum HistoryError: LocalizedError, Equatable {
    case missingContent
    case editTooLarge
    case cleanupFailed
    case pasteFailed
    case filePermissionDenied(paths: [String], requiresFullDiskAccess: Bool)
    case fileMissing(name: String, paths: [String])
    case fileUnavailable(name: String, paths: [String])

    var errorDescription: String? {
        switch self {
        case .missingContent:
            return "记录不存在或正文不完整，未写入剪贴板。"
        case .editTooLarge:
            return "编辑内容超过 64 KiB，请缩短后保存。"
        case .cleanupFailed:
            return "部分缓存文件未能清除，请重试清除操作。"
        case .pasteFailed:
            return "无法写入剪贴板。"
        case .filePermissionDenied(_, let requiresFullDiskAccess):
            if requiresFullDiskAccess {
                return "没有权限访问该应用目录（如微信/飞书），macOS 会拦截文件复制。请开启「完全磁盘访问权限」。"
            }
            return "没有权限访问该文件夹，macOS 会拦截文件复制。请在系统设置中授权文件夹或「完全磁盘访问权限」。"
        case .fileMissing(let name, _):
            return "原文件「\(name)」已移动或删除，无法作为文件复制。"
        case .fileUnavailable(let name, _):
            return "无法读取「\(name)」，未写入剪贴板。"
        }
    }
}

/// Writes and payload changes share one lock. Each reader has its own WAL snapshot.
final class ClipDatabase: @unchecked Sendable {
    static let inlineTextThresholdBytes = 64 * 1024
    let sidecarDirectory: URL
    private let dbPath: String
    private let db: OpaquePointer
    private let writeLock = NSLock()
    private var hasWritesSinceCheckpoint = false

    init(customDirectory: URL? = nil) throws {
        let base = customDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "RopyGlass", directoryHint: .isDirectory)
        sidecarDirectory = base.appending(path: "Payloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sidecarDirectory, withIntermediateDirectories: true)
        dbPath = base.appending(path: "history.sqlite3").path
        db = try Self.open(dbPath, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        try exec("""
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA foreign_keys = ON;
        PRAGMA wal_autocheckpoint = 200;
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
        checkpointIfNeeded(force: true)
    }

    deinit { sqlite3_close(db) }

    private static func open(_ path: String, flags: Int32) throws -> OpaquePointer {
        var conn: OpaquePointer?
        guard sqlite3_open_v2(path, &conn, flags, nil) == SQLITE_OK, let conn else {
            let error = SQLiteStatement.error(conn)
            sqlite3_close(conn)
            throw error
        }
        return conn
    }

    func read<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try Task.checkCancellation()
        let conn = try Self.open(dbPath, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX)
        defer { sqlite3_close(conn) }
        sqlite3_progress_handler(conn, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        return try body(conn)
    }

    func sidecarURL(for filename: String) -> URL {
        sidecarDirectory.appending(component: filename, directoryHint: .notDirectory)
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw SQLiteStatement.error(db) }
    }

    private func run(_ sql: String, _ args: [SQLValue]) throws {
        let statement = try SQLiteStatement(db, sql, args)
        _ = try statement.next()
    }

    private struct PayloadChanges {
        var created: Set<String> = []
        var obsolete: Set<String> = []
    }

    private func transaction<T>(_ body: (inout PayloadChanges) throws -> T) throws -> T {
        writeLock.lock()
        defer { writeLock.unlock() }
        var changes = PayloadChanges()
        let result: T
        try exec("BEGIN IMMEDIATE;")
        do {
            result = try body(&changes)
            try exec("COMMIT;")
            hasWritesSinceCheckpoint = true
        } catch {
            try? exec("ROLLBACK;")
            try? removeFiles(changes.created)
            throw error
        }
        // A failed COMMIT must never leave an old record pointing at a deleted file.
        try removeFiles(changes.obsolete)
        return result
    }

    func checkpointIfNeeded(force: Bool = false) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard force || hasWritesSinceCheckpoint else { return }
        var logFrames: Int32 = 0
        var checkpointedFrames: Int32 = 0
        let status = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &checkpointedFrames)
        if status == SQLITE_OK {
            hasWritesSinceCheckpoint = false
        }
    }

    private func store(_ data: Data, named name: String, changes: inout PayloadChanges) throws -> String {
        let url = sidecarURL(for: name)
        if !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
            changes.created.insert(name)
        }
        return name
    }

    private func removeFiles(_ names: Set<String>) throws {
        var failed = false
        for name in names where Self.isManagedPayload(name) {
            let url = sidecarURL(for: name)
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey])
                if values.isRegularFile == true { try FileManager.default.removeItem(at: url) }
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                continue
            } catch { failed = true }
        }
        if failed { throw HistoryError.cleanupFailed }
    }

    private static func isManagedPayload(_ name: String) -> Bool {
        name.wholeMatch(of: #/[0-9a-f]{64}\.(txt|rtf|png)/#) != nil
    }

    @discardableResult
    func upsert(_ payload: NewClipPayload, maxRegularRecords: Int) throws -> (id: Int64, inserted: Bool) {
        let hash = payload.contentHash
        let files = payload.filePaths.isEmpty ? nil : String(decoding: try JSONEncoder().encode(payload.filePaths), as: UTF8.self)
        return try transaction { changes in
            let previous = try SQLiteStatement(db, "SELECT id, sidecar_file, rtf_sidecar_file FROM clips WHERE content_hash = ?", [.text(hash)])
            let exists = try previous.next()
            let id = exists ? previous.int(0) : nil
            let oldFile = exists ? previous.text(1) : nil
            let oldRTF = exists ? previous.text(2) : nil
            var text = payload.plainText
            var sidecar: String?
            if let image = payload.imageData {
                sidecar = try store(image, named: "\(hash).png", changes: &changes)
            } else if payload.kind != .file && text.utf8.count > Self.inlineTextThresholdBytes {
                sidecar = try store(Data(text.utf8), named: "\(hash).txt", changes: &changes)
                let bytes = text.utf8
                var end = bytes.index(bytes.startIndex, offsetBy: Self.inlineTextThresholdBytes)
                while bytes[end] & 0xc0 == 0x80 { end = bytes.index(before: end) }
                text = String(decoding: bytes[..<end], as: UTF8.self)
            }
            var rtf: String?
            if let data = payload.rtfData {
                // Distinct formats of the same text need separate names until commit.
                let key = ClipClassifier.sha256Hex(Data(hash.utf8) + data)
                rtf = try store(data, named: "\(key).rtf", changes: &changes)
            }
            if let oldFile, oldFile != sidecar { changes.obsolete.insert(oldFile) }
            if let oldRTF, oldRTF != rtf { changes.obsolete.insert(oldRTF) }
            let now = Date().timeIntervalSince1970
            try run("""
                INSERT INTO clips (content_hash, kind, plain_text, preview_snippet, byte_size,
                    source_bundle_id, source_app_name, sidecar_file, rtf_sidecar_file, file_paths_json,
                    color_hex, image_width, image_height, created_at, last_copied_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(content_hash) DO UPDATE SET
                    kind=excluded.kind, plain_text=excluded.plain_text, preview_snippet=excluded.preview_snippet,
                    byte_size=excluded.byte_size, sidecar_file=excluded.sidecar_file,
                    rtf_sidecar_file=excluded.rtf_sidecar_file, file_paths_json=excluded.file_paths_json,
                    color_hex=excluded.color_hex, last_copied_at=excluded.last_copied_at,
                    copy_count=clips.copy_count+1
                """, [.text(hash), .text(payload.kind.rawValue), .text(text), .text(payload.previewSnippet),
                       .integer(payload.byteSize), .text(payload.sourceAppBundleID), .text(payload.sourceAppName),
                       .text(sidecar), .text(rtf), .text(files), .text(payload.colorHex),
                       .integer(Int64(payload.imageWidth)), .integer(Int64(payload.imageHeight)), .real(now), .real(now)])
            if let id { return (id, false) }
            let insertedID = sqlite3_last_insert_rowid(db)
            try trim(maxRegularRecords, changes: &changes)
            return (insertedID, true)
        }
    }

    func updateOCRText(clipID: Int64, ocrText: String) throws {
        try writeLock.withLock {
            try run("UPDATE clips SET ocr_text=? WHERE id=?", [.text(ocrText), .integer(clipID)])
            hasWritesSinceCheckpoint = true
        }
    }

    @discardableResult
    func updateEditedText(clipID: Int64, newText: String) throws -> Int64 {
        guard newText.utf8.count <= Self.inlineTextThresholdBytes else { throw HistoryError.editTooLarge }
        let hash = ClipClassifier.sha256Hex(newText)
        let color = ClipClassifier.parseColorHex(newText)
        let kind: ClipKind = color != nil ? .color : (ClipClassifier.looksLikeCode(newText) ? .code : .text)
        return try transaction { changes in
            let old = try SQLiteStatement(db, """
                SELECT is_pinned, is_favorite, copy_count, sidecar_file, rtf_sidecar_file, last_copied_at, created_at
                FROM clips WHERE id=? AND kind IN ('text','richText','code')
                """, [.integer(clipID)])
            guard try old.next() else { throw HistoryError.missingContent }
            let duplicate = try SQLiteStatement(db, "SELECT id FROM clips WHERE content_hash=? AND id!=?", [.text(hash), .integer(clipID)])
            if try duplicate.next() {
                let survivor = duplicate.int(0)
                try run("""
                    UPDATE clips SET is_pinned=MAX(is_pinned,?), is_favorite=MAX(is_favorite,?),
                    copy_count=copy_count+?, last_copied_at=MAX(last_copied_at,?), created_at=MIN(created_at,?) WHERE id=?
                    """, [.integer(old.int(0)), .integer(old.int(1)), .integer(old.int(2)), .real(old.double(5)),
                           .real(old.double(6)), .integer(survivor)])
                try delete(where: "id=\(clipID)", changes: &changes)
                return survivor
            }
            if let name = old.text(3) { changes.obsolete.insert(name) }
            if let name = old.text(4) { changes.obsolete.insert(name) }
            try run("""
                UPDATE clips SET plain_text=?, preview_snippet=?, byte_size=?, content_hash=?, kind=?,
                color_hex=?, sidecar_file=NULL, rtf_sidecar_file=NULL WHERE id=?
                """, [.text(newText), .text(ClipClassifier.makeSnippet(newText)), .integer(Int64(newText.utf8.count)),
                       .text(hash), .text(kind.rawValue), .text(color), .integer(clipID)])
            return clipID
        }
    }

    func setPinned(clipID: Int64, pinned: Bool) throws {
        try writeLock.withLock {
            try run("UPDATE clips SET is_pinned=? WHERE id=?", [.integer(pinned ? 1 : 0), .integer(clipID)])
            hasWritesSinceCheckpoint = true
        }
    }

    func setFavorite(clipID: Int64, favorite: Bool) throws {
        try writeLock.withLock {
            try run("UPDATE clips SET is_favorite=? WHERE id=?", [.integer(favorite ? 1 : 0), .integer(clipID)])
            hasWritesSinceCheckpoint = true
        }
    }

    private func delete(where predicate: String, changes: inout PayloadChanges) throws {
        let rows = try SQLiteStatement(db, "DELETE FROM clips WHERE \(predicate) RETURNING sidecar_file, rtf_sidecar_file")
        while try rows.next() {
            if let name = rows.text(0) { changes.obsolete.insert(name) }
            if let name = rows.text(1) { changes.obsolete.insert(name) }
        }
    }

    func deleteClip(clipID: Int64) throws {
        try transaction { try delete(where: "id=\(clipID)", changes: &$0) }
    }

    func clearHistory(_ action: ClearHistoryAction) throws {
        try transaction { changes in
            try delete(where: action == .all ? "1" : "is_pinned=0 AND is_favorite=0", changes: &changes)
            // Old versions could write a file and then discard its name on a duplicate.
            let files = try FileManager.default.contentsOfDirectory(atPath: sidecarDirectory.path)
            changes.obsolete.formUnion(files.filter(Self.isManagedPayload))
            let kept = try SQLiteStatement(db, "SELECT sidecar_file, rtf_sidecar_file FROM clips")
            while try kept.next() {
                if let name = kept.text(0) { changes.obsolete.remove(name) }
                if let name = kept.text(1) { changes.obsolete.remove(name) }
            }
        }
        checkpointIfNeeded(force: true)
    }

    func trimOverflow(maxRegularRecords: Int) throws {
        try transaction { try trim(maxRegularRecords, changes: &$0) }
    }

    private func trim(_ limit: Int, changes: inout PayloadChanges) throws {
        try delete(where: """
            id IN (SELECT id FROM clips WHERE is_pinned=0 AND is_favorite=0
                   ORDER BY last_copied_at DESC, id DESC LIMIT -1 OFFSET \(max(20, limit)))
            """, changes: &changes)
    }

    func fetchFullPlainText(clipID: Int64) throws -> String {
        try read { conn in
            let row = try SQLiteStatement(conn, "SELECT plain_text, sidecar_file, byte_size FROM clips WHERE id=?", [.integer(clipID)])
            guard try row.next() else { throw HistoryError.missingContent }
            let text: String?
            if let name = row.text(1) {
                text = try String(contentsOf: sidecarURL(for: name), encoding: .utf8)
            } else {
                text = row.text(0)
            }
            guard let text, text.utf8.count == row.int(2) else { throw HistoryError.missingContent }
            return text
        }
    }

    func fetchPlainTextByteWindow(clipID: Int64, offsetBytes: Int, maxBytes: Int) throws -> Data {
        try read { conn in
            let row = try SQLiteStatement(conn, "SELECT SUBSTR(CAST(plain_text AS BLOB), ?, ?) FROM clips WHERE id=?",
                                          [.integer(Int64(offsetBytes + 1)), .integer(Int64(maxBytes)), .integer(clipID)])
            guard try row.next() else { throw HistoryError.missingContent }
            return row.data(0)
        }
    }
}
