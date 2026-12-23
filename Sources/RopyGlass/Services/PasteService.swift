import AppKit
import Foundation

@MainActor
enum PasteService {
    /// Write item back to NSPasteboard without recompressing PNGs.
    static func writeToPasteboard(
        item: ClipItem,
        database: ClipDatabase,
        asPlainTextOnly: Bool,
        monitor: ClipboardMonitor?
    ) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.kind {
        case .file:
            if asPlainTextOnly {
                pb.setString(item.filePaths.joined(separator: "\n"), forType: .string)
            } else {
                let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
                pb.writeObjects(urls)
            }
        case .image:
            if let sidecar = item.sidecarFilename,
               let pngData = try? Data(contentsOf: database.sidecarURL(for: sidecar)) {
                pb.setData(pngData, forType: .png)
            }
        case .richText, .text, .code, .color:
            let fullText = database.fetchFullPlainText(clipID: item.id) ?? item.plainText
            if !asPlainTextOnly,
               let rtfFile = item.rtfSidecarFilename,
               let rtfData = try? Data(contentsOf: database.sidecarURL(for: rtfFile)) {
                pb.setData(rtfData, forType: .rtf)
            }
            pb.setString(fullText, forType: .string)
        }

        monitor?.ignoreNextChangeCount(pb.changeCount)
    }

    static func writePlainText(_ text: String, monitor: ClipboardMonitor?) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        monitor?.ignoreNextChangeCount(pb.changeCount)
    }
}
