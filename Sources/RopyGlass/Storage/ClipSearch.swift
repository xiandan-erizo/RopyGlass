import Foundation

struct SearchCriteria: Equatable {
    var query: String = ""
    var filter: ClipFilter = .all
    var favoritesOnly: Bool = false
    var caseSensitive: Bool = false
    var wholeWord: Bool = false
    var limit: Int = 200
}

extension ClipDatabase {
    func fetchClips(_ criteria: SearchCriteria) throws -> [ClipItem] {
        let query = criteria.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matcher = try TextMatcher(query: query, criteria: criteria)
        var clauses: [String] = []
        switch criteria.filter {
        case .all: break
        case .text: clauses.append("kind IN ('text', 'richText', 'code', 'color')")
        case .image: clauses.append("kind='image'")
        case .file: clauses.append("kind='file'")
        }
        if criteria.favoritesOnly { clauses.append("is_favorite=1") }
        if !query.isEmpty {
            let predicates = ["plain_text", "ocr_text", "source_app_name"].map { field in
                criteria.caseSensitive ? "instr(\(field),?1)>0" : "instr(lower(\(field)),lower(?1))>0"
            }
            clauses.append("((sidecar_file IS NOT NULL AND kind!='image') OR \(predicates.joined(separator: " OR ")))")
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let refine = !query.isEmpty && criteria.wholeWord
        // Refine the current row, not a second SELECT per result. Apply the limit after refinement.
        let sql = """
            SELECT id, content_hash, kind, substr(plain_text,1,4096), preview_snippet, byte_size,
                   source_bundle_id, source_app_name, is_pinned, is_favorite, ocr_text,
                   sidecar_file, rtf_sidecar_file, file_paths_json, color_hex,
                   image_width, image_height, created_at, last_copied_at, copy_count
                   \(refine ? ", plain_text" : "")
            FROM clips \(whereSQL) ORDER BY is_pinned DESC, last_copied_at DESC, id DESC
            """
        return try read { connection in
            let row = try SQLiteStatement(connection, sql, query.isEmpty ? [] : [.text(query)])
            var result: [ClipItem] = []
            while result.count < criteria.limit, try row.next() {
                try Task.checkCancellation()
                if !query.isEmpty, let file = row.text(11), row.text(2) != ClipKind.image.rawValue {
                    if !matcher.matches(row.text(7)), !matcher.matches(row.text(10)),
                       !matcher.matchesFile(sidecarURL(for: file), length: row.int(5)) { continue }
                } else if refine, !matcher.matches(row.text(20)), !matcher.matches(row.text(10)), !matcher.matches(row.text(7)) {
                    continue
                }
                let pathsData = row.data(13)
                let paths = pathsData.isEmpty ? [] : try JSONDecoder().decode([String].self, from: pathsData)
                result.append(ClipItem(
                    id: row.int(0), contentHash: row.text(1) ?? "", kind: ClipKind(rawValue: row.text(2) ?? "") ?? .text,
                    plainText: row.text(3) ?? "", previewSnippet: row.text(4) ?? "", byteSize: row.int(5),
                    sourceAppBundleID: row.text(6), sourceAppName: row.text(7),
                    isPinned: row.int(8) != 0, isFavorite: row.int(9) != 0, ocrText: row.text(10),
                    sidecarFilename: row.text(11), rtfSidecarFilename: row.text(12), filePaths: paths,
                    colorHex: row.text(14), imageWidth: Int(row.int(15)), imageHeight: Int(row.int(16)),
                    createdAt: Date(timeIntervalSince1970: row.double(17)), lastCopiedAt: Date(timeIntervalSince1970: row.double(18)),
                    copyCount: Int(row.int(19))
                ))
            }
            return result
        }
    }
}

private struct TextMatcher {
    let query: String
    let regex: NSRegularExpression?
    let caseSensitive: Bool

    init(query: String, criteria: SearchCriteria) throws {
        self.query = query
        caseSensitive = criteria.caseSensitive
        if criteria.wholeWord && !query.isEmpty {
            let literal = NSRegularExpression.escapedPattern(for: query)
            regex = try NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])\(literal)(?![\\p{L}\\p{N}_])",
                                            options: criteria.caseSensitive ? [] : [.caseInsensitive])
        } else { regex = nil }
    }

    func matches(_ text: String?, isStart: Bool = true, isEnd: Bool = true) -> Bool {
        guard let text, !text.isEmpty else { return false }
        if let regex {
            let start = isStart ? 0 : 1
            let end = text.utf16.count - (isEnd ? 0 : 1)
            guard end > start else { return false }
            return regex.firstMatch(in: text, options: .withTransparentBounds,
                                    range: NSRange(location: start, length: end - start)) != nil
        }
        return text.range(of: query, options: caseSensitive ? [] : .caseInsensitive) != nil
    }

    func matchesFile(_ url: URL, length: Int64) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        // Overlap by a full match plus both neighboring characters. A chunk edge is not a word boundary.
        let overlap = query.utf8.count * 4 + 16
        let window = max(128 * 1024, 2 * overlap)
        var offset = 0
        while !Task.isCancelled, let data = try? file.read(upToCount: window), !data.isEmpty {
            let last = offset + data.count >= length
            var bytes = data[...]
            while let first = bytes.first, first & 0xc0 == 0x80 { bytes = bytes.dropFirst() }
            if !last {
                while let end = bytes.last, end & 0xc0 == 0x80 { bytes = bytes.dropLast() }
                if let end = bytes.last, end >= 0xc0 { bytes = bytes.dropLast() }
            }
            if matches(String(decoding: bytes, as: UTF8.self), isStart: offset == 0, isEnd: last) { return true }
            if last || data.count <= overlap { break }
            offset += data.count - overlap
            do { try file.seek(toOffset: UInt64(offset)) } catch { return false }
        }
        return false
    }
}
