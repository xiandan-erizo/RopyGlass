import AppKit
import CryptoKit
import Foundation

enum ClipKind: String, Codable, CaseIterable, Identifiable {
    case text
    case richText
    case code
    case color
    case image
    case file

    var id: String { rawValue }

    var badgeLabel: String {
        switch self {
        case .text: return "文本"
        case .richText: return "富文本"
        case .code: return "代码"
        case .color: return "色值"
        case .image: return "图片"
        case .file: return "文件"
        }
    }

    var symbolName: String {
        switch self {
        case .text: return "text.alignleft"
        case .richText: return "doc.richtext"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .color: return "paintpalette"
        case .image: return "photo"
        case .file: return "folder"
        }
    }
}

enum ClipFilter: String, CaseIterable, Identifiable {
    case all
    case text
    case image
    case file

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .text: return "文本"
        case .image: return "图片"
        case .file: return "文件"
        }
    }
}

enum LayoutStyle: String, CaseIterable {
    case list
    case grid
}

struct ClipItem: Identifiable, Hashable {
    let id: Int64
    let contentHash: String
    let kind: ClipKind
    var plainText: String
    var previewSnippet: String
    let byteSize: Int64
    let sourceAppBundleID: String?
    let sourceAppName: String?
    var isPinned: Bool
    var isFavorite: Bool
    var ocrText: String?
    let sidecarFilename: String?
    let rtfSidecarFilename: String?
    let filePaths: [String]
    let colorHex: String?
    let imageWidth: Int
    let imageHeight: Int
    let createdAt: Date
    var lastCopiedAt: Date
    var copyCount: Int

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    var relativeTimeString: String {
        let delta = max(0, Int(Date().timeIntervalSince(lastCopiedAt)))
        if delta < 45 { return "刚刚" }
        if delta < 3600 { return "\(delta / 60)m" }
        if delta < 86_400 { return "\(delta / 3600)h" }
        if delta < 172_800 { return "昨天" }
        return Self.shortDateFormatter.string(from: lastCopiedAt)
    }

    var formattedByteSize: String {
        ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
    }
}

enum ClipClassifier {
    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    /// Fast path to extract 0...255 RGB channels from an already-normalized `#RRGGBB` string.
    static func rgbComponents(fromHex hex: String) -> (r: Int, g: Int, b: Int)? {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : hex[...]
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return (
            r: Int((value >> 16) & 0xFF),
            g: Int((value >> 8) & 0xFF),
            b: Int(value & 0xFF)
        )
    }

    /// Fast path to convert an already-normalized `#RRGGBB` string into an `NSColor` without regex.
    static func nsColor(fromHex hex: String) -> NSColor? {
        guard let rgb = rgbComponents(fromHex: hex) else { return nil }
        return NSColor(
            srgbRed: CGFloat(rgb.r) / 255.0,
            green: CGFloat(rgb.g) / 255.0,
            blue: CGFloat(rgb.b) / 255.0,
            alpha: 1.0
        )
    }

    /// Parse #RGB, #RRGGBB, or rgb(r, g, b) strings into normalized #RRGGBB.
    static func parseColorHex(_ raw: String) -> (hex: String, nsColor: NSColor)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 32 else { return nil }

        if let match = trimmed.wholeMatch(of: #/#([0-9a-fA-F]{6}|[0-9a-fA-F]{3})/#) {
            let digits = String(match.1)
            let full: String
            if digits.count == 3 {
                full = digits.map { "\($0)\($0)" }.joined()
            } else {
                full = digits
            }
            guard let value = UInt32(full, radix: 16) else { return nil }
            let r = CGFloat((value >> 16) & 0xFF) / 255.0
            let g = CGFloat((value >> 8) & 0xFF) / 255.0
            let b = CGFloat(value & 0xFF) / 255.0
            return ("#" + full.uppercased(), NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0))
        }

        if let match = trimmed.wholeMatch(of: #/rgb\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*\)/#) {
            guard let r = Int(match.1), let g = Int(match.2), let b = Int(match.3),
                  (0...255).contains(r), (0...255).contains(g), (0...255).contains(b) else {
                return nil
            }
            let hex = String(format: "#%02X%02X%02X", r, g, b)
            return (
                hex,
                NSColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
            )
        }
        return nil
    }

    /// Lightweight heuristic to render developer code snippets in a monospace well.
    static func looksLikeCode(_ text: String) -> Bool {
        let sample = String(text.prefix(1200))
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
           (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            return true
        }
        let markers = [
            "func ", "fn ", "let ", "const ", "import ", "struct ", "class ",
            "pub fn ", "SELECT ", "FROM ", "#!/", "=>", "->", "println!", "console.log"
        ]
        var hits = 0
        for marker in markers where sample.contains(marker) {
            hits += 1
            if hits >= 2 { return true }
        }
        return sample.contains("\n    ") && (sample.contains("{") || sample.contains(";"))
    }

    static func makeSnippet(_ text: String, maxChars: Int = 260) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= maxChars {
            return collapsed
        }
        return String(collapsed.prefix(maxChars)) + "…"
    }
}
