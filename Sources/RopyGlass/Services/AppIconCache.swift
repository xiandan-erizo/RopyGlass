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
        let icon = ClipFile.metadataOnly(appURL.path) ? NSWorkspace.shared.icon(for: .applicationBundle)
            : NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 32, height: 32)
        cache[bundleID] = icon
        return icon
    }

    func fileIcon(forPath path: String) -> NSImage {
        let ext = (path as NSString).pathExtension.lowercased()
        let key = ext.isEmpty ? "generic:file" : "ext:\(ext)"
        if let hit = fileIconCache[key] {
            return hit
        }

        let icon: NSImage
        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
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
