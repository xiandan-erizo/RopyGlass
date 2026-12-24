import Foundation

enum ClipFile {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp"]

    static func url(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .inferFromPath)
    }

    private static let protectedRoots = ["/volumes/", "/system/volumes/", "/network/", "/net/", "/dev/"] +
        ["downloads", "desktop", "documents", "pictures", "movies", "music", "library", ".trash"]
        .map { NSHomeDirectory().lowercased() + "/" + $0 + "/" }

    /// Lexical checks only. Do not resolve a symlink or ask Foundation to infer directory status here.
    static func metadataOnly(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.contains("//"), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return true }
        let normalized = path.lowercased() + "/"
        return protectedRoots.contains { normalized.hasPrefix($0) }
    }

    /// Only on a background worker, after ruling out protected paths. Don't follow links into them.
    static func canInspect(_ path: String) -> Bool {
        guard !metadataOnly(path) else { return false }
        // macOS exposes /var and /tmp via system links to /private. Do not follow user links.
        var prefix = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" : ""
        for component in path.split(separator: "/") {
            prefix += "/" + component
            var info = stat()
            guard lstat(prefix, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return false }
        }
        return true
    }
}
