import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private var cache: [String: NSImage] = [:]
    private var missingBundleIDs: Set<String> = []
    private var fileIconCache: [String: NSImage] = [:]

    func icon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let hit = cache[bundleID] {
            return hit
        }
        if missingBundleIDs.contains(bundleID) {
            return nil
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            missingBundleIDs.insert(bundleID)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 22, height: 22)
        cache[bundleID] = icon
        return icon
    }

    /// Cached native macOS Finder icon for a file path (falls back to extension type icon if moved).
    func fileIcon(forPath path: String) -> NSImage {
        let url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        let ext = url.pathExtension.lowercased()

        // Cache key: folders or bundle-like dirs by path (custom icons), regular files by extension (unless .app).
        let key: String
        if exists && (isDir.boolValue || ext == "app") {
            key = "path:\(path)"
        } else if !ext.isEmpty {
            key = "ext:\(ext)"
        } else if exists {
            key = "path:\(path)"
        } else {
            key = "generic:file"
        }

        if let hit = fileIconCache[key] {
            return hit
        }

        let icon: NSImage
        if exists {
            icon = NSWorkspace.shared.icon(forFile: path)
        } else if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            icon = NSWorkspace.shared.icon(for: utType)
        } else {
            icon = NSWorkspace.shared.icon(for: .data)
        }
        icon.size = NSSize(width: 26, height: 26)
        if fileIconCache.count > 256 {
            fileIconCache.removeAll(keepingCapacity: true)
        }
        fileIconCache[key] = icon
        return icon
    }
}
