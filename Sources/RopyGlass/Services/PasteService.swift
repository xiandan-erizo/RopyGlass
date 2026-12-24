import AppKit
import ImageIO

enum PasteService {
    enum Prepared {
        case text(String, rtf: Data?)
        case image(Data)
        case files([String], pixels: Pixels?)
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
            let pixels = item.filePaths.count == 1 ? filePixels(item.filePaths[0]) : nil
            return .files(item.filePaths, pixels: pixels)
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

    private static func filePixels(_ path: String) -> Pixels? {
        let url = ClipFile.url(path)
        guard ClipFile.imageExtensions.contains(url.pathExtension.lowercased()), ClipFile.canInspect(path),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
              let size = info.fileSize, (1...24 * 1024 * 1024).contains(size),
              let data = try? Data(contentsOf: url), data.count == size, !Task.isCancelled,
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
        case .files(let paths, let pixels):
            items = try paths.map { path in
                let url = ClipFile.url(path)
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
        guard pb.writeObjects(items) else { throw HistoryError.pasteFailed }
        if case .files(let paths, _) = prepared { pb.setPropertyList(paths, forType: .init("NSFilenamesPboardType")) }
        monitor?.skipCurrentContents()
    }

    @MainActor static func writePlainText(_ text: String, monitor: ClipboardMonitor?) {
        let pb = monitor?.pasteboard ?? .general
        pb.clearContents()
        pb.setString(text, forType: .string)
        monitor?.skipCurrentContents()
    }
}
