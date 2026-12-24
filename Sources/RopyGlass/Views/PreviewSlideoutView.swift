import AppKit
import SwiftUI

struct PreviewSlideoutView: View {
    @Bindable var appState: AppState
    @State private var copiedField: String?
    @State private var copiedOCR: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            previewHeader
            hairlineDivider
            previewContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            hairlineDivider
            previewFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(
            IslandSurfaceModifier(
                enabled: appState.useMultiIslandLayout,
                cornerRadius: FloatingGlassPanel.islandCornerRadius,
                glassStyle: appState.glassBackdropStyle
            )
        )
        .onChange(of: appState.selectedID) { _, _ in
            copiedField = nil
            copiedOCR = false
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07))
            .frame(height: 0.5)
            .padding(.horizontal, 12)
    }

    private var previewHeader: some View {
        HStack(spacing: 8) {
            if let item = appState.selectedItem {
                Label(item.kind.badgeLabel, systemImage: item.kind.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.88))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.075))
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.35), lineWidth: 0.5)
                            )
                    )

                Text(item.kind == .file && item.byteSize == 0 ? "\(item.copyCount) 次" : "\(item.formattedByteSize) · \(item.copyCount) 次")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Spacer()

                if item.kind == .text || item.kind == .code || item.kind == .richText {
                    if appState.isEditingText {
                        GlassCapsuleActionButton(title: "保存", symbol: "checkmark", prominent: true) {
                            appState.saveInlineEdit()
                        }
                    } else {
                        let tooLargeToEdit = item.byteSize > Int64(BoundedPreviewLoader.chunkBudgetBytes)
                        GlassIconButton(
                            symbol: "square.and.pencil",
                            diameter: 24,
                            iconSize: 11.5,
                            isDisabled: tooLargeToEdit,
                            help: tooLargeToEdit ? "内容超过 64 KB，暂不支持行内编辑" : "直接编辑文本内容"
                        ) {
                            appState.beginInlineEdit(item)
                        }
                    }
                }
            } else {
                Text("预览")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            GlassIconButton(
                symbol: "xmark",
                diameter: 24,
                iconSize: 10.5,
                help: "关闭预览 (Space)"
            ) {
                appState.isPreviewOpen = false
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9.5)
    }

    @ViewBuilder
    private var previewContent: some View {
        if appState.isEditingText {
            TextEditor(text: $appState.editingDraft)
                .disabled(appState.isUpdatingList)
                .font(.system(size: 12.5, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(10)
        } else if let item = appState.selectedItem,
                  item.kind == .color,
                  let hex = item.colorHex,
                  let nsColor = ClipClassifier.nsColor(fromHex: hex) {
            colorSpecimenPreview(hex: hex, nsColor: nsColor)
        } else {
            switch appState.currentPreview {
            case .loading:
                ProgressView().controlSize(.small)

            case .nativeImage(let url):
                NativeImagePreviewView(url: url, external: appState.selectedItem?.kind == .file)
                    .id(url)

            case .quickLookFile(let url):
                QuickLookPreviewRepresentable(url: url)
                    .padding(8)

            case .boundedText(let preview):
                let fileURL = preview.fileURL
                VStack(spacing: 0) {
                    if let fileURL, (appState.selectedItem?.filePaths.count ?? 0) > 1 {
                        HStack {
                            Button {
                                appState.selectedSubFilePath = nil
                                appState.refreshBoundedPreview()
                            } label: {
                                Label("返回文件清单", systemImage: "chevron.left")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.94))
                            .foregroundStyle(Color.accentColor)
                            Spacer()
                            Text(fileURL.lastPathComponent)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        hairlineDivider
                    }

                    TextKit2PreviewRepresentable(
                        preview: preview,
                        isMonospaced: appState.selectedItem?.kind == .code || fileURL != nil
                    )
                    .id(preview.id)

                    if preview.hasMore || preview.hardWrappedLines > 0 {
                        truncationBanner(
                            loadedBytes: preview.loadedBytes,
                            totalBytes: preview.totalBytes,
                            hasMore: preview.hasMore,
                            wrappedCount: preview.hardWrappedLines,
                            fileURL: fileURL
                        )
                    }
                }

            case .binaryFileMeta(let url, let size, let modifiedAt, let uti):
                VStack(spacing: 11) {
                    Spacer()
                    Image(nsImage: AppIconCache.shared.fileIcon(forPath: url.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 56, height: 56)
                    Text(url.lastPathComponent)
                        .font(.system(size: 14, weight: .semibold))
                        .multilineTextAlignment(.center)
                    Text(size > 0 ? "\(uti) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))" : uti)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(url.deletingLastPathComponent().path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                    if let modifiedAt {
                        Text("修改时间：\(modifiedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    GlassCapsuleActionButton(title: "在访达中显示", symbol: "folder", prominent: true) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .padding(.top, 2)
                    Spacer()
                }
                .padding(16)

            case .multiFileList(let entries):
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(entries) { entry in
                            HStack(spacing: 9) {
                                Image(nsImage: AppIconCache.shared.fileIcon(forPath: entry.url.path))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 22, height: 22)
                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(entry.url.lastPathComponent)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    Text(entry.url.deletingLastPathComponent().path)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Text(entry.formattedSize)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.primary.opacity(0.05))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onTapGesture {
                                if entry.exists && !entry.isDirectory {
                                    appState.selectedSubFilePath = entry.url.path
                                    appState.refreshBoundedPreview()
                                } else {
                                    NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                                }
                            }
                        }
                    }
                    .padding(10)
                }

            case .unavailable(let reason):
                ContentUnavailableView(
                    "无法预览",
                    systemImage: "eye.slash",
                    description: Text(reason)
                )
            }
        }
    }

    private func colorSpecimenPreview(hex: String, nsColor: NSColor) -> some View {
        let swatchColor = Color(nsColor: nsColor)
        let rgb = ClipClassifier.rgbComponents(fromHex: hex)
        let rgbString = rgb.map { "rgb(\($0.r), \($0.g), \($0.b))" } ?? hex
        let swiftUIString = rgb.map {
            String(
                format: "Color(red: %.3f, green: %.3f, blue: %.3f)",
                Double($0.r) / 255.0,
                Double($0.g) / 255.0,
                Double($0.b) / 255.0
            )
        } ?? hex

        return VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(swatchColor)
                .frame(height: 178)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.45), Color.white.opacity(0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                )
                .shadow(color: swatchColor.opacity(0.32), radius: 16, x: 0, y: 8)

            VStack(spacing: 6) {
                colorFormatRow(label: "HEX", value: hex)
                colorFormatRow(label: "RGB", value: rgbString)
                colorFormatRow(label: "SwiftUI", value: swiftUIString)
            }

            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private func colorFormatRow(label: String, value: String) -> some View {
        let isCopied = copiedField == label
        return Button {
            PasteService.writePlainText(value, monitor: appState.monitor)
            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                copiedField = label
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                if copiedField == label {
                    withAnimation(.easeOut(duration: 0.16)) {
                        copiedField = nil
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .leading)

                Text(value)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 6)

                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(isCopied ? Color.green : Color.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8.5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.08 : 0.28), lineWidth: 0.5)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.98))
    }

    private func truncationBanner(
        loadedBytes: Int,
        totalBytes: Int64,
        hasMore: Bool,
        wrappedCount: Int,
        fileURL: URL?
    ) -> some View {
        let loadedStr = ByteCountFormatter.string(fromByteCount: Int64(loadedBytes), countStyle: .file)
        let totalStr = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)

        return HStack(spacing: 8) {
            Image(systemName: "bolt.shield.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                if hasMore {
                    Text("已采样前 \(loadedStr) / 共 \(totalStr) · 按 ↵ 仍完整粘贴")
                        .font(.system(size: 10.5, weight: .medium))
                } else if wrappedCount > 0 {
                    Text("已对 \(wrappedCount) 处超长单行做 240 字符软切块 (↪)")
                        .font(.system(size: 10.5, weight: .medium))
                }
            }

            Spacer()

            if hasMore {
                GlassCapsuleActionButton(title: "加载 +64 KB") {
                    appState.loadMorePreviewChunk()
                }
            } else if let fileURL {
                GlassCapsuleActionButton(title: "访达定位") {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6.5)
        .background(Color.orange.opacity(0.09))
    }

    private var previewFooter: some View {
        HStack(spacing: 8) {
            if let item = appState.selectedItem {
                if let appName = item.sourceAppName {
                    HStack(spacing: 5) {
                        if let icon = AppIconCache.shared.icon(forBundleID: item.sourceAppBundleID) {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 14, height: 14)
                                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        }
                        Text(appName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let ocr = item.ocrText, !ocr.isEmpty {
                    GlassCapsuleActionButton(
                        title: copiedOCR ? "已复制 OCR" : "复制 OCR",
                        symbol: copiedOCR ? "checkmark" : "text.viewfinder"
                    ) {
                        PasteService.writePlainText(ocr, monitor: appState.monitor)
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                            copiedOCR = true
                        }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(1200))
                            withAnimation(.easeOut(duration: 0.16)) {
                                copiedOCR = false
                            }
                        }
                    }
                }
            }
            Spacer()
            GlassCapsuleActionButton(title: "粘贴 ↵", prominent: true) {
                appState.confirmSelection(asPlainTextOnly: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
    }
}
