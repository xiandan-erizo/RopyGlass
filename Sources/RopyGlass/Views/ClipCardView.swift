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
        if isSelected {
            shape
                .fill(Color.primary.opacity(0.12))
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.15), lineWidth: 0.6)
                )
        } else if isHovered {
            shape.fill(Color.primary.opacity(0.065))
        } else if compactGrid {
            shape
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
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
        .padding(.horizontal, 11)
        .padding(.vertical, item.kind == .image ? 8 : 8.5)
    }

    // MARK: - Compact Grid Layout

    private var gridLayout: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                sourceIconView(size: 14)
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
                if isHovered {
                    hoverActionsRow
                } else if index < 9 {
                    shortcutLabel
                }
            }

            if item.kind == .image {
                imageCardContent(height: 82)
            } else {
                primaryBody
            }
        }
        .padding(10)
        .frame(minHeight: 88, alignment: .topLeading)
    }

    // MARK: - Subviews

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
                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8)
                    )
            } else {
                sourceIconView(size: 20)
            }
        case .file:
            Image(systemName: item.filePaths.count > 1 ? "doc.on.doc.fill" : "doc.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
                .lineLimit(1)

        case .code:
            Text(item.previewSnippet)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(compactGrid ? 4 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.black.opacity(0.16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
                        )
                )

        case .text, .richText:
            Text(item.previewSnippet)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .lineSpacing(1.5)
                .lineLimit(compactGrid ? 4 : 2)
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
        if let appName = item.sourceAppName, !appName.isEmpty {
            parts.append(appName)
        }
        switch item.kind {
        case .richText, .code, .color:
            parts.append(item.kind.badgeLabel)
        default:
            break
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func imageCardContent(height: CGFloat) -> some View {
        if let sidecar = item.sidecarFilename {
            ZStack(alignment: .bottomTrailing) {
                AsyncThumbnailView(url: database.sidecarURL(for: sidecar), height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
                    )

                Text("\(item.imageWidth)×\(item.imageHeight) · \(item.formattedByteSize)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(6)
            }
        } else {
            Text(item.previewSnippet)
                .font(.system(size: 12.5))
        }
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        if isHovered {
            hoverActionsRow
        } else if index < 9 {
            shortcutLabel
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
                .foregroundStyle(isHovered ? (hoverTint ?? Color.primary) : tint)
                .frame(width: 22, height: 22)
                .background(
                    Circle().fill(isHovered ? Color.primary.opacity(0.12) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(help)
    }
}
