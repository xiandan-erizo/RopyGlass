import AppKit
import Darwin
import ImageIO

enum PasteService {
    struct PreparedFile: Equatable {
        let path: String
        let isDirectory: Bool
    }

    enum Prepared {
        case text(String, rtf: Data?)
        case image(Data)
        case files([PreparedFile], pixels: Pixels?)
    }

    struct Pixels {
        let type: NSPasteboard.PasteboardType
        let data: Data
        var pngSource: Data? = nil
    }

    /// AppKit asks for this representation only if the receiver explicitly requests PNG.
    private final class PNGProvider: NSObject, NSPasteboardItemDataProvider {
        private let source: Data

        init(_ source: Data) { self.source = source }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            guard type == .png, let bitmap = NSBitmapImageRep(data: source),
                  let png = bitmap.representation(using: .png, properties: [:]) else { return }
            item.setData(png, forType: .png)
        }
    }

    /// The system pasteboard must stay intact until all required data has been read.
    @concurrent static func prepare(item: ClipItem, database: ClipDatabase, plainOnly: Bool) async throws -> Prepared {
        try Task.checkCancellation()
        switch item.kind {
        case .file:
            guard !item.filePaths.isEmpty else { throw HistoryError.missingContent }
            if plainOnly { return .text(item.filePaths.joined(separator: "\n"), rtf: nil) }
            return try prepareFiles(item.filePaths)
        case .image:
            guard let sidecar = item.sidecarFilename else { throw HistoryError.missingContent }
            let data = try Data(contentsOf: database.sidecarURL(for: sidecar))
            guard !data.isEmpty, data.count == item.byteSize else { throw HistoryError.missingContent }
            return .image(data)
        case .richText, .text, .code, .color:
            let text = try database.fetchFullPlainText(clipID: item.id)
            var rtf: Data?
            if !plainOnly, let file = item.rtfSidecarFilename {
                rtf = try Data(contentsOf: database.sidecarURL(for: file))
            }
            return .text(text, rtf: rtf)
        }
    }

    private static func prepareFiles(_ paths: [String]) throws -> Prepared {
        var prepared: [PreparedFile] = []
        prepared.reserveCapacity(paths.count)
        var pixels: Pixels?

        for path in paths {
            try Task.checkCancellation()
            let name = (path as NSString).lastPathComponent
            guard ClipFile.isValidPath(path), !ClipFile.isDevice(path) else {
                throw HistoryError.fileUnavailable(name: name.isEmpty ? path : name, paths: paths)
            }
            if ClipFile.isNetworkOrDevice(path) {
                prepared.append(PreparedFile(path: path, isDirectory: false))
                continue
            }

            let fd = open(path, O_RDONLY | O_NONBLOCK)
            guard fd >= 0 else {
                switch errno {
                case EPERM, EACCES:
                    throw HistoryError.filePermissionDenied(paths: paths, requiresFullDiskAccess: ClipFile.isAppDataPath(path))
                case ENOENT, ENOTDIR:
                    throw HistoryError.fileMissing(name: name, paths: paths)
                default:
                    throw HistoryError.fileUnavailable(name: name, paths: paths)
                }
            }

            var st = stat()
            guard fstat(fd, &st) == 0 else {
                let code = errno
                close(fd)
                if code == EPERM || code == EACCES {
                    throw HistoryError.filePermissionDenied(paths: paths, requiresFullDiskAccess: ClipFile.isAppDataPath(path))
                }
                throw HistoryError.fileUnavailable(name: name, paths: paths)
            }

            let mode = st.st_mode & S_IFMT
            if mode == S_IFDIR {
                // Exercise directory read access so TCC-denied directories fail here instead of silently in pboard.
                if let dir = fdopendir(fd) {
                    errno = 0
                    _ = readdir(dir)
                    let readErr = errno
                    closedir(dir)
                    if readErr == EPERM || readErr == EACCES {
                        throw HistoryError.filePermissionDenied(paths: paths, requiresFullDiskAccess: ClipFile.isAppDataPath(path))
                    }
                } else {
                    let code = errno
                    close(fd)
                    if code == EPERM || code == EACCES {
                        throw HistoryError.filePermissionDenied(paths: paths, requiresFullDiskAccess: ClipFile.isAppDataPath(path))
                    }
                    throw HistoryError.fileUnavailable(name: name, paths: paths)
                }
                prepared.append(PreparedFile(path: path, isDirectory: true))
                continue
            }

            guard mode == S_IFREG else {
                close(fd)
                throw HistoryError.fileUnavailable(name: name, paths: paths)
            }

            if paths.count == 1 {
                pixels = filePixels(path: path, fd: fd, size: Int64(st.st_size))
            }
            close(fd)
            prepared.append(PreparedFile(path: path, isDirectory: false))
        }

        return .files(prepared, pixels: pixels)
    }

    private static func filePixels(path: String, fd: Int32, size: Int64) -> Pixels? {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ClipFile.imageExtensions.contains(ext),
              (1...Int64(24 * 1024 * 1024)).contains(size),
              ClipFile.hasNoUserSymlink(path) else { return nil }

        let target = Int(size)
        var data = Data(count: target)
        var offset = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while offset < target {
                if Task.isCancelled { return false }
                let n = Darwin.read(fd, base.advanced(by: offset), target - offset)
                if n > 0 {
                    offset += n
                } else if n == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return offset == target
        }
        guard ok, !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              h > 0, w > 0, w <= 32_000_000 / h else { return nil }
        switch CGImageSourceGetType(source) as String? {
        case "public.png": return Pixels(type: .png, data: data)
        case "public.tiff": return Pixels(type: .tiff, data: data, pngSource: data)
        default:
            // One native bitmap representation; don't re-decode the TIFF to eagerly encode a second PNG.
            guard let tiff = NSBitmapImageRep(data: data)?.tiffRepresentation else { return nil }
            return Pixels(type: .tiff, data: tiff, pngSource: data)
        }
    }

    @MainActor static func publish(_ prepared: Prepared, monitor: ClipboardMonitor?) throws {
        let pb = monitor?.pasteboard ?? .general
        let items: [NSPasteboardItem]
        switch prepared {
        case .text(let text, let rtf):
            let item = NSPasteboardItem()
            if let rtf { item.setData(rtf, forType: .rtf) }
            guard item.setString(text, forType: .string) else { throw HistoryError.pasteFailed }
            items = [item]
        case .image(let data):
            let item = NSPasteboardItem()
            guard item.setData(data, forType: .png) else { throw HistoryError.pasteFailed }
            items = [item]
        case .files(let files, let pixels):
            items = try files.map { file in
                let url = ClipFile.url(file.path, isDirectory: file.isDirectory)
                let item = NSPasteboardItem()
                guard item.setString(url.absoluteString, forType: .fileURL) else { throw HistoryError.pasteFailed }
                if let pixels {
                    item.setData(pixels.data, forType: pixels.type)
                    if let source = pixels.pngSource {
                        item.setDataProvider(PNGProvider(source), forTypes: [.png])
                    }
                } else {
                    item.setString(url.lastPathComponent, forType: .string)
                }
                return item
            }
        }
        pb.clearContents()
        // AppKit synthesizes NSFilenamesPboardType automatically from public.file-url; calling
        // setPropertyList afterward breaks CFPasteboard sandbox extension validation (-20).
        guard pb.writeObjects(items) else { throw HistoryError.pasteFailed }
        monitor?.skipCurrentContents()
    }

    @MainActor static func writePlainText(_ text: String, monitor: ClipboardMonitor?) {
        let pb = monitor?.pasteboard ?? .general
        pb.clearContents()
        pb.setString(text, forType: .string)
        monitor?.skipCurrentContents()
    }
}
