import Foundation

enum ClipFile {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp"]

    static func url(_ path: String, isDirectory: Bool? = nil) -> URL {
        if let isDirectory {
            return URL(filePath: path, directoryHint: isDirectory ? .isDirectory : .notDirectory)
        }
        return URL(filePath: path, directoryHint: .inferFromPath)
    }

    private static let networkOrDeviceRoots = ["/volumes/", "/system/volumes/", "/network/", "/net/", "/dev/"]
    private static let protectedUserRoots = ["downloads", "desktop", "documents", "pictures", "movies", "music", "library", ".trash"]
        .map { NSHomeDirectory().lowercased() + "/" + $0 + "/" }
    private static let appDataRoots = ["library/containers/", "library/group containers/", "library/application support/"]
        .map { NSHomeDirectory().lowercased() + "/" + $0 }
    private static let protectedRoots = networkOrDeviceRoots + protectedUserRoots

    /// Lexical validity check only.
    static func isValidPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("//") && !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    }

    static func isDevice(_ path: String) -> Bool {
        (path.lowercased() + "/").hasPrefix("/dev/")
    }

    static func isNetworkOrDevice(_ path: String) -> Bool {
        let normalized = path.lowercased() + "/"
        return networkOrDeviceRoots.contains { normalized.hasPrefix($0) }
    }

    static func isAppDataPath(_ path: String) -> Bool {
        let normalized = path.lowercased() + "/"
        return appDataRoots.contains { normalized.hasPrefix($0) }
    }

    /// Lexical checks only. Do not resolve a symlink or ask Foundation to infer directory status here.
    static func metadataOnly(_ path: String) -> Bool {
        guard isValidPath(path) else { return true }
        let normalized = path.lowercased() + "/"
        return protectedRoots.contains { normalized.hasPrefix($0) }
    }

    /// Checks that every path component is a real directory/file rather than a user symlink.
    static func hasNoUserSymlink(_ path: String) -> Bool {
        guard isValidPath(path), !isNetworkOrDevice(path) else { return false }
        // macOS exposes /var and /tmp via system links to /private. Do not follow user links.
        var prefix = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" : ""
        for component in path.split(separator: "/") {
            prefix += "/" + component
            var info = stat()
            guard lstat(prefix, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return false }
        }
        return true
    }

    /// Only on a background worker, after ruling out protected paths. Don't follow links into them.
    static func canInspect(_ path: String) -> Bool {
        guard !metadataOnly(path) else { return false }
        return hasNoUserSymlink(path)
    }
}
