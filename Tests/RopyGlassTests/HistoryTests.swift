import AppKit
import SQLite3
import Testing
@testable import RopyGlass

final class TestHistory {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let db: ClipDatabase

    init() throws { db = try ClipDatabase(customDirectory: root) }
    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func add(_ text: String, rtf: Data? = nil, limit: Int = 300) throws -> Int64 {
        let payload = try #require(ClipboardSnapshot.text(text, rtf: rtf).payload())
        return try db.upsert(payload, maxRegularRecords: limit).id
    }

    func externalConnection(_ work: (OpaquePointer) throws -> Void) throws {
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(root.appending(path: "history.sqlite3").path, &connection, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(connection) }
        try #require(status == SQLITE_OK)
        try work(try #require(connection))
    }
}

struct HistoryTests {
    @Test func blockedAndAbortedWritesKeepOriginalFiles() throws {
        let history = try TestHistory()
        let long = String(repeating: "x", count: 65536) + "tail"
        let id = try history.add(long)
        try history.externalConnection { conn in
            try #require(sqlite3_exec(conn, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
            #expect(throws: (any Error).self) { try history.db.clearHistory(.regular) }
            #expect(throws: (any Error).self) { try history.db.deleteClip(clipID: id) }
            try #require(sqlite3_exec(conn, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
            let sql = "CREATE TRIGGER noInsert BEFORE INSERT ON clips BEGIN SELECT RAISE(ABORT,'test'); END;"
            try #require(sqlite3_exec(conn, sql, nil, nil, nil) == SQLITE_OK)
            #expect(throws: (any Error).self) { try history.add(long + "another") }
        }
        #expect(try history.db.fetchFullPlainText(clipID: id) == long)
        let files = try FileManager.default.contentsOfDirectory(atPath: history.db.sidecarDirectory.path)
        #expect(files == [ClipClassifier.sha256Hex(long) + ".txt"])
    }

    @Test func dedupRegistersPayloadsAndClearOnlyReclaimsOwnedFiles() throws {
        let history = try TestHistory()
        let db = history.db
        let long = String(repeating: "A", count: 65542)
        try history.externalConnection { conn in
            let statement = try SQLiteStatement(conn, """
                INSERT INTO clips (content_hash,kind,plain_text,preview_snippet,byte_size,created_at,last_copied_at)
                VALUES (?,'text',?,'A',65542,0,0)
                """, [.text(ClipClassifier.sha256Hex(long)), .text(long)])
            _ = try statement.next()
        }
        let id = try history.add(long)
        let plain = try history.add("plain")
        let rich = try history.add("plain", rtf: Data("format".utf8))
        #expect(plain == rich)
        let items = try db.fetchClips(SearchCriteria())
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.copyCount == 2 })
        #expect(items.first { $0.id == id }?.sidecarFilename != nil)
        #expect(items.first { $0.id == rich }?.rtfSidecarFilename != nil)
        try db.setPinned(clipID: id, pinned: true)
        let orphan = db.sidecarURL(for: ClipClassifier.sha256Hex("old") + ".rtf")
        try Data([1]).write(to: orphan)
        try Data([2]).write(to: db.sidecarURL(for: "unrelated.txt"))
        try db.clearHistory(.regular)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(try db.fetchFullPlainText(clipID: id) == long)
        try db.clearHistory(.all)
        #expect(try db.fetchClips(SearchCriteria()).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: db.sidecarDirectory.path) == ["unrelated.txt"])
    }

    @Test func editingMergesFlagsAndCountsAndRollsBackOnFailure() throws {
        let history = try TestHistory()
        let db = history.db
        let first = try history.add("first")
        let second = try history.add("second", rtf: Data([44]))
        try db.setPinned(clipID: first, pinned: true)
        try db.setFavorite(clipID: second, favorite: true)
        try history.externalConnection { conn in
            let sql = "CREATE TRIGGER noDelete BEFORE DELETE ON clips BEGIN SELECT RAISE(ABORT,'test'); END;"
            try #require(sqlite3_exec(conn, sql, nil, nil, nil) == SQLITE_OK)
            #expect(throws: (any Error).self) { try db.updateEditedText(clipID: second, newText: "first") }
            try #require(sqlite3_exec(conn, "DROP TRIGGER noDelete", nil, nil, nil) == SQLITE_OK)
        }
        #expect(try db.fetchClips(SearchCriteria()).count == 2)
        let id = try db.updateEditedText(clipID: second, newText: "first")
        #expect(id == first)
        try db.clearHistory(.regular)
        let kept = try #require(db.fetchClips(SearchCriteria()).first)
        #expect(kept.isFavorite && kept.isPinned)
        #expect(kept.copyCount == 2)
        #expect(throws: HistoryError.editTooLarge) {
            try db.updateEditedText(clipID: first, newText: String(repeating: "B", count: 65537))
        }
    }

    @Test func fullSearchAndChunkBoundaries() throws {
        let history = try TestHistory()
        let text = String(repeating: "x", count: 131068) + " SampleWord next" + String(repeating: "y", count: 2000) + " 中文结尾"
        try history.add(text)
        let db = history.db
        #expect(try db.fetchClips(SearchCriteria(query: "中文结尾")).count == 1)
        #expect(try db.fetchClips(SearchCriteria(query: "sampleword", wholeWord: true)).count == 1)
        #expect(try db.fetchClips(SearchCriteria(query: "sampleword", caseSensitive: true)).isEmpty)
        #expect(try db.fetchClips(SearchCriteria(query: "Sam", wholeWord: true)).isEmpty)
        #expect(try db.fetchClips(SearchCriteria(query: "SampleWord", caseSensitive: true, wholeWord: true)).count == 1)
        try history.add("x.y")
        try history.add("xzy")
        #expect(try db.fetchClips(SearchCriteria(query: "x.y", wholeWord: true)).count == 1)
    }

    @Test func previewAdvancesAtUnicodeBoundariesAndKeepsAllLines() async throws {
        let history = try TestHistory()
        let value = String(repeating: "a\n", count: 32767) + "b中" + String(repeating: "文\n", count: 2000) + "end"
        let file = history.root.appending(path: "dense.txt")
        try Data(value.utf8).write(to: file)
        try history.add(value)
        let payload = try #require(ClipboardSnapshot.files([file.path]).payload())
        try history.db.upsert(payload, maxRegularRecords: 300)
        for item in try history.db.fetchClips(SearchCriteria()) {
            let initial = try await BoundedPreviewLoader.load(database: history.db, item: item)
            guard case .boundedText(let first) = initial else { Issue.record("Expected text"); return }
            #expect(first.loadedBytes == 65535)
            #expect(first.hasMore)
            let next = try await BoundedPreviewLoader.load(database: history.db, item: item, previous: first)
            guard case .boundedText(let second) = next else { Issue.record("Expected another chunk"); return }
            #expect(second.id == first.id)
            #expect(second.chunks.count == 2)
            #expect(second.chunks.joined() == value)
            #expect(!second.hasMore)
        }
    }

    @Test func filePolicyAndBadPixels() async throws {
        let history = try TestHistory()
        let path = NSHomeDirectory() + "/Downloads/nonexistent.png"
        #expect(ClipFile.metadataOnly(path))
        #expect(ClipFile.metadataOnly(NSHomeDirectory() + "/desktop/sample"))
        #expect(ClipFile.metadataOnly("/Volumes/Shared/example"))
        #expect(ClipFile.metadataOnly("/private/../Users/file"))
        let link = history.root.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: ClipFile.url(path))
        #expect(!ClipFile.canInspect(link.path))
        let payload = try #require(ClipboardSnapshot.image(Data(), fallback: [path]).payload())
        #expect(payload.kind == .file)
        try history.db.upsert(payload, maxRegularRecords: 300)
        let item = try #require(history.db.fetchClips(SearchCriteria()).first)
        let result = try await BoundedPreviewLoader.load(database: history.db, item: item)
        guard case .binaryFileMeta = result else { Issue.record("Expected metadata only"); return }
        await #expect(throws: HistoryError.self) {
            _ = try await PasteService.prepare(item: item, database: history.db, plainOnly: false)
        }
        let plain = try await PasteService.prepare(item: item, database: history.db, plainOnly: true)
        guard case .text(path, nil) = plain else { Issue.record("Expected plain path fallback"); return }
    }

    @Test func walCheckpointTruncatesLogAfterWrites() throws {
        let history = try TestHistory()
        for i in 0..<25 {
            try history.add("checkpoint-entry-\(i)-" + String(repeating: "z", count: 512))
        }
        let walURL = history.root.appending(path: "history.sqlite3-wal")
        history.db.checkpointIfNeeded()
        let walSize = (try? walURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        #expect(walSize == 0)
        #expect(try history.db.fetchClips(SearchCriteria()).count == 25)
    }
}
