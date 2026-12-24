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

/// Native Finder-grade sandboxed Quick Look preview (PDF, Office, Audio/Video, Archives).
/// Debounces `previewItem` updates briefly so rapid hover sweeps never deadlock QuickLook's XPC helper.
struct QuickLookPreviewRepresentable: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var pendingWork: DispatchWorkItem?
        var currentURL: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero)!
        view.autostarts = true
        view.shouldCloseWithWindow = false
        schedulePreview(url, on: view, coordinator: context.coordinator, delay: 0.08)
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        guard context.coordinator.currentURL != url else { return }
        schedulePreview(url, on: nsView, coordinator: context.coordinator, delay: 0.12)
    }

    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: Coordinator) {
        coordinator.pendingWork?.cancel()
        coordinator.pendingWork = nil
        coordinator.currentURL = nil
        nsView.previewItem = nil
        nsView.close()
    }

    private func schedulePreview(_ url: URL, on view: QLPreviewView, coordinator: Coordinator, delay: TimeInterval) {
        coordinator.pendingWork?.cancel()
        coordinator.currentURL = url
        let work = DispatchWorkItem { [weak view] in
            guard let view, coordinator.currentURL == url else { return }
            view.previewItem = url as NSURL
        }
        coordinator.pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// TextKit 2 (`NSTextView(usingTextLayoutManager: true)`) viewport-lazy text view for instant 64 KiB+ rendering.
struct TextKit2PreviewRepresentable: NSViewRepresentable {
    let preview: TextPreview
    let isMonospaced: Bool

    final class Coordinator { var renderedCount = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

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
        guard let storage = textView.textStorage, context.coordinator.renderedCount < preview.chunks.count else { return }
        storage.beginEditing()
        for chunk in preview.chunks.dropFirst(context.coordinator.renderedCount) {
            storage.append(NSAttributedString(string: chunk, attributes: [.font: desiredFont, .foregroundColor: NSColor.labelColor]))
        }
        storage.endEditing()
        context.coordinator.renderedCount = preview.chunks.count
    }
}

/// Tactile macOS shortcut keycap badge matching refined first-party footer controls.
struct KeyCapBadge: View {
    let label: String
    var prominent: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Text(label)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(prominent ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 5.5)
            .frame(minWidth: 20, minHeight: 18)
            .background(
                shape
                    .fill(
                        prominent
                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14)
                            : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.055)
                    )
                    .overlay(
                        shape.strokeBorder(
                            prominent
                                ? Color.accentColor.opacity(0.32)
                                : Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12),
                            lineWidth: 0.5
                        )
                    )
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.05), radius: 1, y: 0.5)
            )
    }
}

/// Exterior-only double drop shadow that keeps glass interiors 100% crystal pure without muddy darkening.
struct OuterIslandShadow<S: Shape>: View {
    let shape: S
    var ambientRadius: CGFloat = 11
    var ambientY: CGFloat = 6
    var ambientOpacity: Double = 0.22
    var contactOpacity: Double = 0.11

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let darkBoost: Double = colorScheme == .dark ? 1.25 : 0.88
        let pad: CGFloat = 24
        ZStack {
            shape
                .fill(Color.black)
                .shadow(color: .black.opacity(ambientOpacity * darkBoost), radius: ambientRadius, x: 0, y: ambientY)
                .shadow(color: .black.opacity(contactOpacity * darkBoost), radius: 2.5, x: 0, y: 1)
                .overlay {
                    shape.blendMode(.destinationOut)
                }
                .padding(pad)
                .compositingGroup()
        }
        .padding(-pad)
        .allowsHitTesting(false)
    }
}

/// Applies an independent compositor-backed Liquid Glass island surface when Multi-Island is active.
struct IslandSurfaceModifier: ViewModifier {
    let enabled: Bool
    var cornerRadius: CGFloat = 22
    var glassStyle: NSGlassEffectView.Style = .regular

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if enabled {
            // Clip the native glass and its content together. Only the outer shadow may extend past the corners.
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            content
                .background {
                    WindowLiquidGlassBackdrop(style: glassStyle, cornerRadius: cornerRadius)
                        .allowsHitTesting(false)
                }
                .clipShape(shape)
                .overlay {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.24 : 0.62),
                                    Color.white.opacity(colorScheme == .dark ? 0.06 : 0.18),
                                    Color.white.opacity(colorScheme == .dark ? 0.11 : 0.30)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.65
                        )
                        .allowsHitTesting(false)
                }
                .background { OuterIslandShadow(shape: shape) }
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
    var clearStyle: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if deboxed {
            let baseGlass: Glass = clearStyle ? .clear : .regular
            content
                .glassEffect(interactive ? baseGlass.interactive() : baseGlass, in: .capsule)
                .background {
                    OuterIslandShadow(
                        shape: Capsule(style: .continuous),
                        ambientRadius: 9,
                        ambientY: 4,
                        ambientOpacity: 0.16,
                        contactOpacity: 0.08
                    )
                }
        } else {
            content
                .background(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.055), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                        .allowsHitTesting(false)
                )
        }
    }
}

/// Tactile micro-scale button style for Apple first-party icon and capsule controls.
struct TactileMicroButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

/// Subtle translucent borderless icon button matching the first-party Liquid Glass language.
struct GlassIconButton: View {
    let symbol: String
    var diameter: CGFloat = 24
    var iconSize: CGFloat = 11.5
    var isDisabled: Bool = false
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isHovered && !isDisabled ? Color.primary : Color.secondary)
                .frame(width: diameter, height: diameter)
                .background(
                    Circle().fill(Color.primary.opacity(isHovered && !isDisabled ? 0.10 : 0.05))
                )
                .contentShape(Circle())
        }
        .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.88))
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1.0)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(help)
    }
}

/// Sleek translucent capsule button used in preview & settings bars instead of heavy boxed system chrome.
struct GlassCapsuleActionButton: View {
    let title: String
    var symbol: String? = nil
    var prominent: Bool = false
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: prominent ? .semibold : .medium))
            }
            .foregroundStyle(prominent ? Color.white : Color.primary.opacity(0.9))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background {
                Capsule()
                    .fill(
                        prominent
                            ? Color.accentColor.opacity(isHovered ? 0.98 : 0.88)
                            : Color.primary.opacity(isHovered ? 0.13 : 0.08)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                Color.white.opacity(prominent ? 0.24 : (colorScheme == .dark ? 0.12 : 0.35)),
                                lineWidth: 0.5
                            )
                    )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.94))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}


/// Each cache has a serial decoder: one thumbnail and one preview can run concurrently.
private actor ImageDecoder {
    func decode(url: URL, maxPixel: Int, external: Bool) -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if external {
            guard ClipFile.canInspect(url.path),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard !Task.isCancelled, let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
    }
}

@MainActor
final class ImageCache {
    static let thumbnail = ImageCache(maxPixel: 480, count: 80)
    static let preview = ImageCache(maxPixel: 1600, count: 16)
    private let decoder = ImageDecoder()
    private let cache = NSCache<NSURL, NSImage>()
    private let maxPixel: Int
    private var generation = 0

    private init(maxPixel: Int, count: Int) {
        self.maxPixel = maxPixel
        cache.countLimit = count
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    func clear() {
        generation &+= 1
        cache.removeAllObjects()
    }

    func load(_ url: URL, external: Bool) async -> NSImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        let current = generation
        guard let image = await decoder.decode(url: url, maxPixel: maxPixel, external: external),
              !Task.isCancelled, current == generation else { return nil }
        let cost = Int(image.size.width * image.size.height * 16)
        cache.setObject(image, forKey: url as NSURL, cost: cost)
        return image
    }
}

/// Instant native image preview without out-of-process QuickLook XPC deadlocks.
struct NativeImagePreviewView: View {
    let url: URL
    let external: Bool
    @State private var image: NSImage?
    @State private var loadFailed = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10),
                                lineWidth: 0.5
                            )
                    )
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.10), radius: 10, y: 4)
                    .padding(14)
            } else if loadFailed {
                ContentUnavailableView(
                    "无法加载图片",
                    systemImage: "photo.badge.exclamationmark",
                    description: Text(url.lastPathComponent)
                )
            } else {
                ProgressView()
                    .controlSize(.small)
                    .opacity(0.65)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            loadFailed = false
            image = ImageCache.thumbnail.cached(url)
            let hd = await ImageCache.preview.load(url, external: external)
            guard !Task.isCancelled else { return }
            if let hd {
                image = hd
            } else if image == nil {
                loadFailed = true
            }
        }
    }
}

struct AsyncThumbnailView: View {
    let url: URL
    let height: CGFloat
    var external = false
    var contentMode: ContentMode = .fit
    var alignment: Alignment = .center
    var innerCornerRadius: CGFloat = 6.5
    @State private var image: NSImage?

    var body: some View {
        // Color.clear strictly accepts the container's proposed bounds so .fill images
        // can never expand or overflow cards inside a LazyVStack / ScrollView.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay(alignment: alignment) {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: contentMode)
                } else {
                    Color.primary.opacity(0.05)
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: innerCornerRadius, style: .continuous))
            .task(id: url) {
                image = ImageCache.thumbnail.cached(url)
                if image == nil {
                    let result = await ImageCache.thumbnail.load(url, external: external)
                    guard !Task.isCancelled else { return }
                    image = result
                }
            }
    }
}
