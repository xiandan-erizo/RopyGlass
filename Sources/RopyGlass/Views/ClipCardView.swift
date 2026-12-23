import AppKit
import SwiftUI

struct ClipCardView: View {
    let item: ClipItem
    let index: Int
    let isSelected: Bool
    let compactGrid: Bool
    let database: ClipDatabase
    let onConfirm: (Bool) -> Void
    let onTogglePin: () -> Void
    let onToggleFavorite: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    private var cardRadius: CGFloat { compactGrid ? 13 : 11 }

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
        .overlay(alignment: .leading) {
            if !compactGrid {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 2.5, height: isSelected ? 18 : 6)
                    .opacity(isSelected ? 0.92 : 0)
                    .padding(.leading, 3)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.14), value: isSelected)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .contentShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            let plainOnly = NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.option)
            onConfirm(plainOnly)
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
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.085))
                .overlay {
                    if let colorTint {
                        shape.fill(colorTint.opacity(0.08))
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.22 : 0.55),
                                Color.white.opacity(colorScheme == .dark ? 0.05 : 0.15)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.6
                    )
                )
        } else if isHovered {
            shape
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.068 : 0.048))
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

    // MARK: - Content-First List Layout

    private var listLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            if item.kind == .image {
                imageCardContent(height: 108)
                listFooterMetaRow
            } else {
                HStack(alignment: .center, spacing: 10) {
                    leadingVisual

                    VStack(alignment: .leading, spacing: 3) {
                        primaryBody
                        compactMetaLine
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    trailingAccessory
                }
            }
        }
        .padding(.leading, item.kind == .image ? 11 : 12)
        .padding(.trailing, 11)
        .padding(.vertical, item.kind == .image ? 8 : 8.5)
    }

    // MARK: - Compact Grid Layout

    private var gridLayout: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                gridHeaderIcon
                Text(item.relativeTimeString)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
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
                trailingAccessory
            }

            if item.kind == .image {
                imageCardContent(height: 64)
            } else if item.kind == .color, let hex = item.colorHex, let nsColor = ClipClassifier.nsColor(fromHex: hex) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: nsColor))
                        .frame(width: 30, height: 30)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.7)
                        )
                        .shadow(color: Color(nsColor: nsColor).opacity(0.38), radius: 5, x: 0, y: 1.5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hex)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                        if let rgb = ClipClassifier.rgbComponents(fromHex: hex) {
                            Text("\(rgb.r), \(rgb.g), \(rgb.b)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.top, 4)
            } else {
                primaryBody
            }
        }
        .padding(10)
        .frame(height: 102, alignment: .topLeading)
    }

    // MARK: - Subviews

    @ViewBuilder
    private var gridHeaderIcon: some View {
        if item.kind == .file, let first = item.filePaths.first {
            Image(nsImage: AppIconCache.shared.fileIcon(forPath: first))
                .resizable()
                .frame(width: 15, height: 15)
        } else {
            sourceIconView(size: 14)
        }
    }

    @ViewBuilder
    private var leadingVisual: some View {
        switch item.kind {
        case .color:
            if let hex = item.colorHex, let nsColor = ClipClassifier.nsColor(fromHex: hex) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: nsColor))
                    .frame(width: 24, height: 24)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.34), lineWidth: 0.8)
                    )
                    .shadow(color: Color(nsColor: nsColor).opacity(0.42), radius: 5, x: 0, y: 1.5)
            } else {
                sourceIconView(size: 20)
            }
        case .file:
            if let first = item.filePaths.first {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: AppIconCache.shared.fileIcon(forPath: first))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 24, height: 24)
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
                .frame(width: 24, height: 24)
            } else {
                Image(systemName: "doc.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        default:
            sourceIconView(size: 20)
                .frame(width: 24, height: 24)
        }
    }

    @ViewBuilder
    private func sourceIconView(size: CGFloat) -> some View {
        if let appIcon = AppIconCache.shared.icon(forBundleID: item.sourceAppBundleID) {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            Image(systemName: item.kind.symbolName)
                .font(.system(size: size * 0.6))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private var primaryBody: some View {
        switch item.kind {
        case .color:
            Text(item.colorHex ?? item.previewSnippet)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)

        case .file:
            Text(item.previewSnippet)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(compactGrid ? 2 : 1)

        case .code:
            Text(item.previewSnippet)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(compactGrid ? 3 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                )

        case .text, .richText:
            Text(item.previewSnippet)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .lineSpacing(1.5)
                .lineLimit(compactGrid ? 3 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .image:
            EmptyView()
        }
    }

    private var compactMetaLine: some View {
        HStack(spacing: 5) {
            if item.kind == .file, let first = item.filePaths.first {
                Text(first)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(metaSummaryText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
            }
            if item.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.yellow.opacity(0.9))
            }
        }
    }

    private var listFooterMetaRow: some View {
        HStack(spacing: 6) {
            sourceIconView(size: 14)

            Text(metaSummaryText)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            if let ocr = item.ocrText, !ocr.isEmpty {
                HStack(spacing: 2.5) {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 9.5))
                    Text("OCR")
                        .font(.system(size: 9.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
            }

            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
            }
            if item.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.yellow.opacity(0.9))
            }

            Spacer(minLength: 4)

            trailingAccessory
        }
    }

    private var metaSummaryText: String {
        var parts: [String] = [item.relativeTimeString]
        if item.kind == .color, let hex = item.colorHex, let rgb = ClipClassifier.rgbComponents(fromHex: hex) {
            parts.append("RGB(\(rgb.r), \(rgb.g), \(rgb.b))")
        }
        if let appName = item.sourceAppName, !appName.isEmpty {
            parts.append(appName)
        }
        switch item.kind {
        case .richText, .code:
            parts.append(item.kind.badgeLabel)
        default:
            break
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func imageCardContent(height: CGFloat) -> some View {
        if let sidecar = item.sidecarFilename {
            let showBadge = isHovered || isSelected
            ZStack(alignment: .bottomTrailing) {
                AsyncThumbnailView(url: database.sidecarURL(for: sidecar), height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.18 : 0.45),
                                        Color.white.opacity(0.06)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.6
                            )
                    )

                Text("\(item.imageWidth)×\(item.imageHeight) · \(item.formattedByteSize)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.94))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.52))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                    )
                    .padding(6)
                    .opacity(showBadge ? 1 : 0)
                    .scaleEffect(showBadge ? 1 : 0.94, anchor: .bottomTrailing)
                    .allowsHitTesting(false)
            }
        } else {
            Text(item.previewSnippet)
                .font(.system(size: 12.5))
        }
    }

    private var trailingAccessory: some View {
        ZStack(alignment: .trailing) {
            if index < 9 {
                shortcutLabel
                    .opacity(isHovered ? 0 : 1)
                    .scaleEffect(isHovered ? 0.9 : 1)
            }

            hoverActionsRow
                .opacity(isHovered ? 1 : 0)
                .scaleEffect(isHovered ? 1 : 0.92, anchor: .trailing)
                .allowsHitTesting(isHovered)
        }
    }

    private var shortcutLabel: some View {
        Text("⌘\(index + 1)")
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(isSelected ? HierarchicalShapeStyle.secondary : .tertiary)
            .monospacedDigit()
    }

    private var hoverActionsRow: some View {
        HStack(spacing: 2) {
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
                .font(.system(size: 11, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isHovered ? (hoverTint ?? Color.primary) : tint)
                .frame(width: 22, height: 22)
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
