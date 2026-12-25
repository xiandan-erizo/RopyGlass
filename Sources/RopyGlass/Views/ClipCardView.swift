import AppKit
import SwiftUI

struct ClipCardView: View {
    let item: ClipItem
    let index: Int
    let isSelected: Bool
    let compactGrid: Bool
    let showBottomDivider: Bool
    let database: ClipDatabase
    let onHoverChange: (Bool) -> Void
    let onConfirm: (Bool) -> Void
    let onTogglePin: () -> Void
    let onToggleFavorite: () -> Void
    let onRevealInFinder: (() -> Void)?
    let onDelete: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    private var cardRadius: CGFloat { compactGrid ? 13 : 12 }

    var body: some View {
        Group {
            if compactGrid {
                gridLayout
            } else {
                listLayout
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(alignment: .bottom) {
            if showBottomDivider {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.065))
                    .frame(height: 0.5)
                    .padding(.horizontal, 14)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.14), value: isSelected)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .contentShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
            onHoverChange(hovering)
        }
        .onTapGesture {
            let plainOnly = NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.option)
            onConfirm(plainOnly)
        }
        .modifier(OptionalFileDragModifier(dragURL: dragExportURL))
    }

    private var dragExportURL: URL? {
        switch item.kind {
        case .file:
            return item.filePaths.first.map { ClipFile.url($0) }
        case .image:
            return item.sidecarFilename.map { database.sidecarURL(for: $0) }
        default:
            return nil
        }
    }

    @ViewBuilder
    private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
        let colorTint: Color? = (compactGrid && item.kind == .color)
            ? item.colorHex.flatMap(ClipClassifier.nsColor(fromHex:)).map { Color(nsColor: $0) }
            : nil

        if isSelected {
            shape
                .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.135))
                .overlay(
                    shape.strokeBorder(
                        colorScheme == .dark
                            ? Color.accentColor.opacity(0.32)
                            : Color.accentColor.opacity(0.16),
                        lineWidth: 0.5
                    )
                )
        } else if isHovered {
            shape
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045))
                .overlay {
                    if let colorTint {
                        shape.fill(colorTint.opacity(0.07))
                    }
                }
        } else if compactGrid {
            shape
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.042 : 0.035))
                .overlay {
                    if let colorTint {
                        shape.fill(
                            LinearGradient(
                                colors: [colorTint.opacity(0.11), colorTint.opacity(0.02)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        Color.white.opacity(colorScheme == .dark ? 0.08 : 0.26),
                        lineWidth: 0.5
                    )
                )
        } else {
            // Keep minimal alpha so macOS .onHover hit-testing fires reliably without creating boxy cards.
            shape.fill(Color.primary.opacity(0.001))
        }
    }

    // MARK: - Unified First-Party List Row

    private var listLayout: some View {
        HStack(alignment: .center, spacing: 12) {
            sourceAppLeadingIcon(size: 28)

            listContentBody
                .frame(maxWidth: .infinity, alignment: .leading)

            if index < 9 {
                shortcutLabel
                    .opacity(isHovered ? 0 : 1)
                    .scaleEffect(isHovered ? 0.9 : 1)
            }
        }
        .overlay(alignment: .trailing) {
            if isHovered {
                hoverActionsPill
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, item.kind == .image ? 8.5 : 9.5)
    }

    @ViewBuilder
    private var listContentBody: some View {
        switch item.kind {
        case .image:
            HStack(alignment: .center, spacing: 12) {
                compactImageThumbnail(
                    url: item.sidecarFilename.map { database.sidecarURL(for: $0) },
                    width: 104,
                    height: 66,
                    alignment: smartImageCropAlignment
                )

                VStack(alignment: .leading, spacing: 4) {
                    if let headline = ocrHeadline {
                        Text(headline)
                            .font(.system(size: 13))
                            .foregroundStyle(.primary)
                            .lineSpacing(1.8)
                            .lineLimit(2)

                        metaSubtitleRow(extraSuffix: imageCompactMetaSuffix)
                    } else {
                        Text(imageSpecLine)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(.primary.opacity(0.84))
                            .monospacedDigit()
                            .lineLimit(1)

                        metaSubtitleRow()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .file:
            if let imgURL = singleImageFileURL {
                HStack(alignment: .center, spacing: 12) {
                    compactImageThumbnail(url: imgURL, width: 104, height: 66, alignment: .center)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.previewSnippet)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .truncationMode(.middle)

                        metaSubtitleRow(extraSuffix: item.byteSize > 0 ? item.formattedByteSize : nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(alignment: .center, spacing: 9) {
                    fileContentBadge(size: 26)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.previewSnippet)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        metaSubtitleRow(extraSuffix: item.byteSize > 0 ? item.formattedByteSize : nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

        case .color:
            HStack(alignment: .center, spacing: 9) {
                colorContentSwatch(size: 24)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.colorHex ?? item.previewSnippet)
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    metaSubtitleRow(extraSuffix: colorRGBSuffix)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .code:
            VStack(alignment: .leading, spacing: 3.5) {
                Text(item.previewSnippet)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .lineLimit(2)

                metaSubtitleRow()
            }

        case .text, .richText:
            VStack(alignment: .leading, spacing: 3.5) {
                Text(item.previewSnippet)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .lineLimit(2)

                metaSubtitleRow()
            }
        }
    }

    // MARK: - Compact Grid Layout

    private var gridLayout: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                sourceAppLeadingIcon(size: 14)
                Text(item.relativeTimeString)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.accentColor)
                }
                if item.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.yellow)
                }
                Spacer(minLength: 2)
                if index < 9 {
                    shortcutLabel
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium, design: .rounded))
                        .opacity(isHovered ? 0 : 1)
                }
            }

            gridContentBody
        }
        .padding(10)
        .frame(height: 102, alignment: .topLeading)
        .overlay(alignment: .topTrailing) {
            if isHovered {
                hoverActionsPill
                    .padding(6)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .topTrailing)))
            }
        }
    }

    @ViewBuilder
    private var gridContentBody: some View {
        switch item.kind {
        case .image:
            if let sidecar = item.sidecarFilename {
                let thumbShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                AsyncThumbnailView(
                    url: database.sidecarURL(for: sidecar),
                    height: 64,
                    contentMode: .fill,
                    alignment: smartImageCropAlignment,
                    innerCornerRadius: 8
                )
                .clipShape(thumbShape)
                .overlay(
                    thumbShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 0.5)
                )
            } else {
                Text(item.previewSnippet).font(.system(size: 12))
            }

        case .color:
            HStack(spacing: 8) {
                colorContentSwatch(size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.colorHex ?? item.previewSnippet)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                    if let rgb = colorRGBSuffix {
                        Text(rgb)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.top, 4)

        case .file:
            if let imgURL = singleImageFileURL {
                let thumbShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                AsyncThumbnailView(
                    url: imgURL,
                    height: 64,
                    external: true,
                    contentMode: .fill,
                    alignment: .center,
                    innerCornerRadius: 8
                )
                .clipShape(thumbShape)
                .overlay(
                    thumbShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 0.5)
                )
            } else {
                HStack(alignment: .center, spacing: 7) {
                    fileContentBadge(size: 24)
                    Text(item.previewSnippet)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(2)
                }
                .padding(.top, 4)
            }

        case .code:
            Text(item.previewSnippet)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary)
                .lineSpacing(1.5)
                .lineLimit(3)

        case .text, .richText:
            Text(item.previewSnippet)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .lineSpacing(1.5)
                .lineLimit(3)
        }
    }

    // MARK: - Subviews

    /// Dedicated left column: 100% source application identity across every clip type.
    @ViewBuilder
    private func sourceAppLeadingIcon(size: CGFloat) -> some View {
        let radius = size * 0.23
        if let appIcon = AppIconCache.shared.icon(forBundleID: item.sourceAppBundleID) {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            Image(systemName: item.kind.symbolName)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(
                    shape
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                        .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                )
        }
    }

    private var smartImageCropAlignment: Alignment {
        guard item.imageWidth > 0, item.imageHeight > 0 else { return .center }
        let aspect = CGFloat(item.imageWidth) / CGFloat(item.imageHeight)
        if aspect > 2.4 { return .leading }
        if aspect < 1.25 { return .top }
        return .center
    }

    @ViewBuilder
    private func compactImageThumbnail(url: URL?, width: CGFloat, height: CGFloat, alignment: Alignment) -> some View {
        let thumbShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if let url {
            AsyncThumbnailView(
                url: url,
                height: height,
                external: item.kind == .file,
                contentMode: .fill,
                alignment: alignment,
                innerCornerRadius: 8
            )
            .frame(width: width, height: height)
            .clipShape(thumbShape)
            .overlay(
                thumbShape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.11),
                    lineWidth: 0.5
                )
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.26 : 0.08), radius: 3.5, x: 0, y: 1)
        } else {
            thumbShape
                .fill(Color.primary.opacity(0.06))
                .frame(width: width, height: height)
        }
    }

    @ViewBuilder
    private func fileContentBadge(size: CGFloat) -> some View {
        if let first = item.filePaths.first {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: AppIconCache.shared.fileIcon(forPath: first))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
                if item.filePaths.count > 1 {
                    Text("\(item.filePaths.count)")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 0.5)
                        .background(Capsule().fill(Color.accentColor))
                        .offset(x: 3, y: 2)
                }
            }
            .frame(width: size, height: size)
        } else {
            Image(systemName: "doc.fill")
                .font(.system(size: size * 0.6))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func colorContentSwatch(size: CGFloat) -> some View {
        if let hex = item.colorHex, let nsColor = ClipClassifier.nsColor(fromHex: hex) {
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(Color(nsColor: nsColor))
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.38), lineWidth: 0.8)
                )
                .shadow(color: Color(nsColor: nsColor).opacity(0.40), radius: 4, x: 0, y: 1.5)
        } else {
            Image(systemName: "paintpalette")
                .font(.system(size: size * 0.6))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }

    private func metaSubtitleRow(extraSuffix: String? = nil) -> some View {
        HStack(spacing: 6) {
            Text(subtitleSummary(extraSuffix: extraSuffix))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.accentColor.opacity(0.88))
            }
            if item.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.yellow.opacity(0.92))
            }
        }
    }

    private var singleImageFileURL: URL? {
        guard item.kind == .file, item.filePaths.count == 1 else { return nil }
        let path = item.filePaths[0]
        // Never touch TCC-protected directories (Downloads, Desktop, Documents, Containers) during passive list rendering.
        guard !ClipFile.metadataOnly(path) else { return nil }
        let url = ClipFile.url(path)
        guard ClipFile.imageExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private var ocrHeadline: String? {
        guard let raw = item.ocrText, !raw.isEmpty else { return nil }
        let compact = String(raw.prefix(256))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return compact.isEmpty ? nil : compact
    }

    private var imageCompactMetaSuffix: String? {
        if item.imageWidth > 0 && item.imageHeight > 0 {
            return "\(item.imageWidth)×\(item.imageHeight) · \(item.formattedByteSize)"
        }
        return item.byteSize > 0 ? item.formattedByteSize : nil
    }

    private var imageSpecLine: String {
        if item.imageWidth > 0 && item.imageHeight > 0 {
            return "PNG · \(item.imageWidth) × \(item.imageHeight) · \(item.formattedByteSize)"
        }
        return item.previewSnippet
    }

    private var colorRGBSuffix: String? {
        guard let hex = item.colorHex, let rgb = ClipClassifier.rgbComponents(fromHex: hex) else { return nil }
        return "RGB(\(rgb.r), \(rgb.g), \(rgb.b))"
    }

    private func subtitleSummary(extraSuffix: String?) -> String {
        var parts: [String] = []
        if let appName = item.sourceAppName, !appName.isEmpty {
            parts.append(appName)
        }
        parts.append(item.relativeTimeString)
        if let extraSuffix, !extraSuffix.isEmpty {
            parts.append(extraSuffix)
        }
        return parts.joined(separator: " · ")
    }

    private var shortcutLabel: some View {
        Text("⌘\(index + 1)")
            .font(.system(size: 13, weight: isSelected ? .semibold : .medium, design: .rounded))
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.82))
            .monospacedDigit()
            .fixedSize()
    }

    private var hoverActionsPill: some View {
        HStack(spacing: 1) {
            if let onRevealInFinder {
                CardHoverActionButton(
                    symbol: "folder",
                    tint: .secondary,
                    help: "在访达中显示 (⌘R)",
                    action: onRevealInFinder
                )
            }
            CardHoverActionButton(
                symbol: item.isFavorite ? "star.fill" : "star",
                tint: item.isFavorite ? .yellow : .secondary,
                help: "收藏 (⌘F)",
                action: onToggleFavorite
            )
            CardHoverActionButton(
                symbol: item.isPinned ? "pin.slash.fill" : "pin",
                tint: item.isPinned ? .accentColor : .secondary,
                help: "置顶 (⌘P)",
                action: onTogglePin
            )
            CardHoverActionButton(
                symbol: "trash",
                tint: .secondary,
                hoverTint: .red,
                help: "删除 (⌘⌫)",
                action: onDelete
            )
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2.5)
        .background(
            Capsule()
                .fill(.regularMaterial)
                .overlay(
                    Capsule()
                        .strokeBorder(
                            Color.white.opacity(colorScheme == .dark ? 0.16 : 0.65),
                            lineWidth: 0.5
                        )
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.10), radius: 5, y: 2)
        )
    }
}

private struct CardHoverActionButton: View {
    let symbol: String
    let tint: Color
    var hoverTint: Color? = nil
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isHovered ? (hoverTint ?? Color.primary) : tint)
                .frame(width: 24, height: 24)
                .background(
                    Circle().fill(isHovered ? Color.primary.opacity(0.12) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.86))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(help)
    }
}

private struct OptionalFileDragModifier: ViewModifier {
    let dragURL: URL?

    func body(content: Content) -> some View {
        if let dragURL {
            content.onDrag {
                NSItemProvider(object: dragURL as NSURL)
            }
        } else {
            content
        }
    }
}
