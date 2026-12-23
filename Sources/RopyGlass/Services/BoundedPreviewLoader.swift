import Foundation

/// Bounded O(1) preview loader: caps every single preview read to 64 KiB and chunks
/// pathological ultra-long single lines (e.g. minified JSON / Base64) into <= 240-char segments.
enum BoundedPreviewResult {
    case quickLookFile(url: URL, fileSize: Int64, modifiedAt: Date?)
    case boundedText(
        text: String,
        loadedBytes: Int,
        totalBytes: Int64,
        nextOffsetBytes: Int?,
        hardWrappedLines: Int,
        sourceFileURL: URL?
    )
    case binaryFileMeta(url: URL, fileSize: Int64, modifiedAt: Date?, utiDescription: String)
    case multiFileList(entries: [FileManifestEntry])
    case unavailable(reason: String)
}

struct FileManifestEntry: Identifiable, Hashable {
    let id: String
    let url: URL
    let exists: Bool
    let isDirectory: Bool
    let byteSize: Int64

    var formattedSize: String {
        isDirectory ? "文件夹" : ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
    }
}

enum BoundedPreviewLoader {
    static let chunkBudgetBytes: Int = 64 * 1024
    static let binarySniffBytes: Int = 8 * 1024
    static let maxSingleLineChars: Int = 240

    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "jsonl", "toml", "yaml", "yml", "xml", "csv", "tsv",
        "log", "rs", "swift", "py", "js", "ts", "tsx", "jsx", "html", "css", "scss", "sql",
        "sh", "zsh", "bash", "c", "h", "cpp", "hpp", "go", "java", "kt", "rb", "php", "ini", "conf", "env"
    ]

    private static let quickLookRichExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "webp", "heic", "gif", "svg", "tiff", "bmp",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "mp4", "mov", "mp3", "wav", "m4a", "rtf", "rtfd"
    ]

    /// Build bounded preview for an in-database text/code/richText clip without loading > 64 KiB at once.
    static func loadDatabaseText(
        database: ClipDatabase,
        item: ClipItem,
        upToBytes: Int = chunkBudgetBytes
    ) -> BoundedPreviewResult {
        let cap = max(chunkBudgetBytes, upToBytes)
        let rawData = database.fetchPlainTextByteWindow(clipID: item.id, offsetBytes: 0, maxBytes: cap)
            ?? Data(item.plainText.utf8.prefix(cap))
        let (decoded, validLen) = decodeUTF8TrimmingBoundary(rawData)
        let safeText = decoded ?? item.previewSnippet
        let normalized = normalizeLongSingleLines(safeText, maxLines: lineCap(forBudget: cap))
        let nextOffset = Int64(validLen) < item.byteSize ? validLen : nil
        return .boundedText(
            text: normalized.output,
            loadedBytes: validLen,
            totalBytes: max(item.byteSize, Int64(validLen)),
            nextOffsetBytes: nextOffset,
            hardWrappedLines: normalized.wrappedCount,
            sourceFileURL: nil
        )
    }

    /// Build bounded preview for local file(s), preventing hangs on FIFOs, multi-GB logs, or binary blobs.
    static func loadFileClip(paths: [String], selectedPath: String? = nil, upToBytes: Int = chunkBudgetBytes) -> BoundedPreviewResult {
        guard !paths.isEmpty else {
            return .unavailable(reason: "记录中不包含有效文件路径")
        }

        if paths.count > 1 && selectedPath == nil {
            let entries = paths.prefix(100).map { path -> FileManifestEntry in
                let url = URL(fileURLWithPath: path)
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
                let exists = FileManager.default.fileExists(atPath: path)
                return FileManifestEntry(
                    id: path,
                    url: url,
                    exists: exists,
                    isDirectory: values?.isDirectory ?? false,
                    byteSize: Int64(values?.fileSize ?? 0)
                )
            }
            return .multiFileList(entries: entries)
        }

        let targetPath = selectedPath ?? paths[0]
        let url = URL(fileURLWithPath: targetPath)

        var st = stat()
        guard stat(targetPath, &st) == 0 else {
            return .unavailable(reason: "文件不存在或已被移动：\(url.lastPathComponent)")
        }

        let mode = st.st_mode & S_IFMT
        if mode == S_IFDIR {
            return .quickLookFile(url: url, fileSize: 0, modifiedAt: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))
        }
        // Reject FIFOs, character/block devices, and sockets so open() never blocks forever.
        guard mode == S_IFREG else {
            return .unavailable(reason: "非常规磁盘文件（管道或设备节点），已跳过内容读取")
        }

        let fileSize = Int64(st.st_size)
        let modifiedAt = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        let ext = url.pathExtension.lowercased()

        if quickLookRichExtensions.contains(ext) {
            return .quickLookFile(url: url, fileSize: fileSize, modifiedAt: modifiedAt)
        }

        // Read strictly up to `cap` bytes from the head of the file
        let cap = max(chunkBudgetBytes, upToBytes)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .binaryFileMeta(url: url, fileSize: fileSize, modifiedAt: modifiedAt, utiDescription: ext.uppercased())
        }
        defer { try? handle.close() }

        let headData = (try? handle.read(upToCount: cap)) ?? Data()
        if headData.isEmpty {
            return .boundedText(
                text: "(空文件)",
                loadedBytes: 0,
                totalBytes: 0,
                nextOffsetBytes: nil,
                hardWrappedLines: 0,
                sourceFileURL: url
            )
        }

        // Binary sniff: NUL byte in first 8 KiB
        if headData.prefix(binarySniffBytes).contains(0x00) {
            if !ext.isEmpty {
                return .quickLookFile(url: url, fileSize: fileSize, modifiedAt: modifiedAt)
            }
            return .binaryFileMeta(url: url, fileSize: fileSize, modifiedAt: modifiedAt, utiDescription: "二进制文件")
        }

        let (decoded, validLen) = decodeUTF8TrimmingBoundary(headData)
        if let decoded {
            let normalized = normalizeLongSingleLines(decoded, maxLines: lineCap(forBudget: cap))
            let nextOffset = Int64(validLen) < fileSize ? validLen : nil
            return .boundedText(
                text: normalized.output,
                loadedBytes: validLen,
                totalBytes: fileSize,
                nextOffsetBytes: nextOffset,
                hardWrappedLines: normalized.wrappedCount,
                sourceFileURL: url
            )
        }

        if textExtensions.contains(ext) {
            let latin = String(decoding: headData, as: UTF8.self)
            let normalized = normalizeLongSingleLines(latin, maxLines: lineCap(forBudget: cap))
            return .boundedText(
                text: normalized.output,
                loadedBytes: headData.count,
                totalBytes: fileSize,
                nextOffsetBytes: Int64(headData.count) < fileSize ? headData.count : nil,
                hardWrappedLines: normalized.wrappedCount,
                sourceFileURL: url
            )
        }

        return .quickLookFile(url: url, fileSize: fileSize, modifiedAt: modifiedAt)
    }

    /// Safely decodes UTF-8 even when a 64 KiB byte slice cuts right through a 2–4 byte UTF-8 scalar.
    private static func decodeUTF8TrimmingBoundary(_ data: Data) -> (String?, Int) {
        if let exact = String(data: data, encoding: .utf8) {
            return (exact, data.count)
        }
        for trim in 1...3 where data.count > trim {
            let sub = data.dropLast(trim)
            if let valid = String(data: sub, encoding: .utf8) {
                return (valid, sub.count)
            }
        }
        return (nil, 0)
    }

    private static func lineCap(forBudget cap: Int) -> Int {
        max(1600, (cap / chunkBudgetBytes) * 1600)
    }

    /// Breaks multi-megabyte single lines (minified JSON / Base64 / SQL dumps) into <= 240-char lines
    /// marked with a subtle `↪ ` continuation prefix so TextKit 2 never stalls shaping a single 64 KB paragraph.
    private static func normalizeLongSingleLines(_ input: String, maxLines: Int) -> (output: String, wrappedCount: Int) {
        var outLines: [String] = []
        outLines.reserveCapacity(min(maxLines, input.count / 48 + 1))
        var wrappedCount = 0

        for rawLine in input.split(separator: "\n", omittingEmptySubsequences: false) {
            let clean = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            if clean.count <= maxSingleLineChars {
                outLines.append(String(clean))
            } else {
                var idx = clean.startIndex
                var first = true
                while idx < clean.endIndex {
                    let end = clean.index(idx, offsetBy: maxSingleLineChars, limitedBy: clean.endIndex) ?? clean.endIndex
                    let piece = String(clean[idx..<end])
                    if first {
                        outLines.append(piece)
                        first = false
                    } else {
                        outLines.append("↪ " + piece)
                        wrappedCount += 1
                    }
                    idx = end
                }
            }
            if outLines.count >= maxLines {
                break
            }
        }
        return (outLines.joined(separator: "\n"), wrappedCount)
    }
}
