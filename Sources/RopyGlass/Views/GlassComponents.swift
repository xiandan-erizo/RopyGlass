import AppKit
import ImageIO
import Quartz
import SwiftUI

/// Compositor-backed AppKit Liquid Glass window base (macOS 26 / 27+).
struct WindowLiquidGlassBackdrop: NSViewRepresentable {
    var style: NSGlassEffectView.Style = .regular
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.style = style
        view.cornerRadius = cornerRadius
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        nsView.style = style
        nsView.cornerRadius = cornerRadius
    }
}

/// Native Finder-grade sandboxed Quick Look preview (PDF, Images, Office, Audio/Video, Archives).
struct QuickLookPreviewRepresentable: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero)!
        view.autostarts = true
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        if (nsView.previewItem as? URL) != url {
            nsView.previewItem = url as NSURL
        }
    }

    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: ()) {
        nsView.previewItem = nil
        nsView.close()
    }
}

/// TextKit 2 (`NSTextView(usingTextLayoutManager: true)`) viewport-lazy text view for instant 64 KiB+ rendering.
struct TextKit2PreviewRepresentable: NSViewRepresentable {
    let text: String
    let isMonospaced: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.widthTracksTextView = true
        textView.font = isMonospaced
            ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            : NSFont.systemFont(ofSize: 13, weight: .regular)
        textView.textColor = .labelColor
        textView.string = text

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let desiredFont = isMonospaced
            ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            : NSFont.systemFont(ofSize: 13, weight: .regular)
        if textView.font != desiredFont {
            textView.font = desiredFont
        }
        if textView.string != text {
            textView.string = text
            textView.scrollToBeginningOfDocument(nil)
        }
    }
}

/// Tactile macOS shortcut keycap badge.
struct KeyCapBadge: View {
    let label: String
    var prominent: Bool = false

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(prominent ? Color.primary : Color.secondary)
            .padding(.horizontal, 4.5)
            .frame(minWidth: 18, minHeight: 16)
            .background(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(Color.primary.opacity(prominent ? 0.14 : 0.08))
            )
    }
}

/// Applies an independent compositor-backed Liquid Glass island surface when Multi-Island is active.
struct IslandSurfaceModifier: ViewModifier {
    let enabled: Bool
    var cornerRadius: CGFloat = 22

    func body(content: Content) -> some View {
        if enabled {
            // Host NSGlassEffectView strictly in a background sibling layer (outside GlassEffectContainer)
            // so compositor Liquid Glass stays behind content and never elevates over scrolling views or forms.
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            content
                .clipShape(shape)
                .background {
                    WindowLiquidGlassBackdrop(style: .regular, cornerRadius: cornerRadius)
                }
        } else {
            content
                .background(Color.primary.opacity(0.02))
        }
    }
}

/// Applies Liquid Glass capsule styling in Multi-Island mode, or a subtle inner surface in Monolithic mode
/// to avoid glass-on-glass nesting inside the outer NSGlassEffectView.
struct CapsuleSurfaceModifier: ViewModifier {
    let deboxed: Bool
    var interactive: Bool = false

    func body(content: Content) -> some View {
        if deboxed {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
        } else {
            content
                .background(Color.primary.opacity(0.06), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                        .allowsHitTesting(false)
                )
        }
    }
}


/// Async downsampled thumbnail cache: avoids decoding full-resolution images on the main thread during scroll.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache: NSCache<NSURL, NSImage> = {
        let c = NSCache<NSURL, NSImage>()
        c.countLimit = 200
        return c
    }()

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL, maxPixel: Int = 520) async -> NSImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        let image: NSImage? = await Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
        }.value
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

struct AsyncThumbnailView: View {
    let url: URL
    let height: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Color.primary.opacity(0.06)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
        .task(id: url) {
            image = ThumbnailCache.shared.cached(url)
            if image == nil { image = await ThumbnailCache.shared.load(url) }
        }
    }
}
