import Foundation

enum BoundedPreviewResult {
    case loading
    case nativeImage(url: URL)
    case quickLookFile(url: URL)
    case boundedText(TextPreview)
    case binaryFileMeta(url: URL, fileSize: Int64, modifiedAt: Date?, utiDescription: String)
    case multiFileList(entries: [FileManifestEntry])
    case unavailable(reason: String)
}

struct TextPreview {
    let id = UUID()
    let totalBytes: Int64
    let fileURL: URL?
    let modifiedAt: Date?
    var chunks: [String] = []
    var loadedBytes = 0
    var hardWrappedLines = 0
    var column = 0
    var hasMore: Bool { loadedBytes < totalBytes }

    mutating func append(_ text: String, bytes: Int) throws {
        var block = ""
        block.reserveCapacity(bytes)
        for character in text {
            if character.isNewline {
                column = 0
            } else {
                if column == 240 {
                    try Task.checkCancellation()
                    block += "\n↪ "
                    hardWrappedLines += 1
                    column = 0
                }
                column += 1
            }
            block.append(character)
        }
        chunks.append(block)
        loadedBytes += bytes
    }
}

struct FileManifestEntry: Identifiable, Hashable {
    let id: String
    let url: URL
    let exists: Bool
    let isDirectory: Bool
    let byteSize: Int64

    var formattedSize: String {
        if isDirectory { return "文件夹" }
        guard byteSize > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
    }
}

enum BoundedPreviewLoader {
    static let chunkBudgetBytes = 64 * 1024
    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "jsonl", "toml", "yaml", "yml", "xml", "csv", "tsv",
        "log", "rs", "swift", "py", "js", "ts", "tsx", "jsx", "html", "css", "scss", "sql",
        "sh", "zsh", "bash", "c", "h", "cpp", "hpp", "go", "java", "kt", "rb", "php", "ini", "conf", "env"
    ]
    private static let quickLookExtensions: Set<String> = [
        "pdf", "svg", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "mp4", "mov", "mp3", "wav", "m4a", "rtf", "rtfd"
    ]

    @concurrent static func load(database: ClipDatabase, item: ClipItem, selectedPath: String? = nil,
                                 previous: TextPreview? = nil) async throws -> BoundedPreviewResult {
        try Task.checkCancellation()
        switch item.kind {
        case .image:
            guard let name = item.sidecarFilename else { throw HistoryError.missingContent }
            return .nativeImage(url: database.sidecarURL(for: name))
        case .file:
            return try loadFileClip(paths: item.filePaths, selectedPath: selectedPath, previous: previous)
        case .text, .richText, .code, .color:
            let offset = previous?.loadedBytes ?? 0
            let data: Data
            if let name = item.sidecarFilename {
                data = try read(database.sidecarURL(for: name), offset: offset)
            } else {
                data = try database.fetchPlainTextByteWindow(clipID: item.id, offsetBytes: offset, maxBytes: chunkBudgetBytes)
            }
            return try decode(data, into: previous ?? TextPreview(totalBytes: item.byteSize, fileURL: nil, modifiedAt: nil))
        }
    }

    private static func read(_ url: URL, offset: Int) throws -> Data {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        if offset > 0 { try handle.seek(toOffset: UInt64(offset)) }
        return try handle.read(upToCount: chunkBudgetBytes) ?? Data()
    }

    private static func loadFileClip(paths: [String], selectedPath: String?, previous: TextPreview?) throws -> BoundedPreviewResult {
        guard let first = paths.first else { return .unavailable(reason: "记录中不包含有效文件路径") }
        if paths.count > 1 && selectedPath == nil {
            let entries = try paths.prefix(100).map { path -> FileManifestEntry in
                try Task.checkCancellation()
                let url = ClipFile.url(path)
                let values = ClipFile.canInspect(path) ? try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) : nil
                return FileManifestEntry(id: path, url: url, exists: values != nil,
                                         isDirectory: values?.isDirectory ?? false, byteSize: Int64(values?.fileSize ?? 0))
            }
            return .multiFileList(entries: entries)
        }

        let path = selectedPath ?? first
        let url = ClipFile.url(path)
        let ext = url.pathExtension.lowercased()
        guard ClipFile.canInspect(path) else {
            let label = ext.isEmpty ? "本地文件" : "\(ext.uppercased()) 文件"
            return .binaryFileMeta(url: url, fileSize: 0, modifiedAt: nil, utiDescription: label)
        }
        var st = stat()
        guard lstat(path, &st) == 0 else { return .unavailable(reason: "文件不存在或已移动") }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFDIR { return .quickLookFile(url: url) }
        guard mode == S_IFREG else { return .unavailable(reason: "已跳过非常规文件") }
        if ClipFile.imageExtensions.contains(ext) { return .nativeImage(url: url) }
        if quickLookExtensions.contains(ext) { return .quickLookFile(url: url) }

        let size = Int64(st.st_size)
        let modified = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
        if let previous, previous.fileURL != url || previous.totalBytes != size || previous.modifiedAt != modified {
            return .unavailable(reason: "文件已改变，请重新打开预览")
        }
        let data = try read(url, offset: previous?.loadedBytes ?? 0)
        if previous == nil, data.prefix(8192).contains(0) {
            if !ext.isEmpty { return .quickLookFile(url: url) }
            return .binaryFileMeta(url: url, fileSize: size, modifiedAt: modified, utiDescription: "二进制文件")
        }
        return try decode(data, into: previous ?? TextPreview(totalBytes: size, fileURL: url, modifiedAt: modified))
    }

    private static func decode(_ data: Data, into current: TextPreview) throws -> BoundedPreviewResult {
        try Task.checkCancellation()
        var preview = current
        guard !data.isEmpty || !preview.hasMore else { throw HistoryError.missingContent }
        // Re-read only an incomplete trailing UTF-8 scalar on the next request.
        let maxTrim = preview.loadedBytes + data.count < preview.totalBytes ? min(3, max(0, data.count - 1)) : 0
        for trim in 0...maxTrim {
            let slice = data.dropLast(trim)
            if let decoded = String(data: slice, encoding: .utf8) {
                try preview.append(data.isEmpty ? "(空文件)" : decoded, bytes: slice.count)
                return .boundedText(preview)
            }
        }
        guard let url = preview.fileURL else { throw HistoryError.missingContent }
        if !textExtensions.contains(url.pathExtension.lowercased()) { return .quickLookFile(url: url) }
        try preview.append(String(decoding: data, as: UTF8.self), bytes: data.count)
        return .boundedText(preview)
    }
}
