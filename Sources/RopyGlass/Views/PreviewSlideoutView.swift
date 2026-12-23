import AppKit
import SwiftUI

struct PreviewSlideoutView: View {
    @Bindable var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            previewHeader
            Divider().opacity(0.18)
            previewContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().opacity(0.16)
            previewFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(IslandSurfaceModifier(enabled: appState.useMultiIslandLayout, cornerRadius: FloatingGlassPanel.islandCornerRadius))
    }

    private var previewHeader: some View {
        HStack(spacing: 8) {
            if let item = appState.selectedItem {
                Label(item.kind.badgeLabel, systemImage: item.kind.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.10)))

                Text("\(item.formattedByteSize) · 复制 \(item.copyCount) 次")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                if item.kind == .text || item.kind == .code || item.kind == .richText {
                    if appState.isEditingText {
                        Button("保存") {
                            appState.saveInlineEdit()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        let tooLargeToEdit = item.byteSize > Int64(BoundedPreviewLoader.chunkBudgetBytes)
                        Button {
                            appState.editingDraft = appState.database.fetchFullPlainText(clipID: item.id) ?? item.plainText
                            appState.isEditingText = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(tooLargeToEdit)
                        .help(tooLargeToEdit ? "内容超过 64 KB，暂不支持行内编辑" : "直接编辑文本内容")
                    }
                }
            } else {
                Text("Space 预览")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            Button {
                appState.isPreviewOpen = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("关闭预览 (Space)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var previewContent: some View {
        if appState.isEditingText {
            TextEditor(text: $appState.editingDraft)
                .font(.system(size: 12.5, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(10)
        } else {
            switch appState.currentPreview {
            case .quickLookFile(let url, _, _):
                QuickLookPreviewRepresentable(url: url)
                    .padding(8)

            case .boundedText(let text, let loadedBytes, let totalBytes, let nextOffset, let wrappedCount, let fileURL):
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
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            Spacer()
                            Text(fileURL.lastPathComponent)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        Divider().opacity(0.3)
                    }

                    TextKit2PreviewRepresentable(
                        text: text,
                        isMonospaced: appState.selectedItem?.kind == .code || fileURL != nil
                    )

                    if nextOffset != nil || wrappedCount > 0 {
                        truncationBanner(
                            loadedBytes: loadedBytes,
                            totalBytes: totalBytes,
                            hasMore: nextOffset != nil,
                            wrappedCount: wrappedCount,
                            fileURL: fileURL
                        )
                    }
                }

            case .binaryFileMeta(let url, let size, let modifiedAt, let uti):
                VStack(spacing: 12) {
                    Spacer()
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 56, height: 56)
                    Text(url.lastPathComponent)
                        .font(.system(size: 14, weight: .semibold))
                        .multilineTextAlignment(.center)
                    Text("\(uti) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if let modifiedAt {
                        Text("修改时间：\(modifiedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                }
                .padding(16)

            case .multiFileList(let entries):
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(entries) { entry in
                            HStack(spacing: 9) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path))
                                    .resizable()
                                    .frame(width: 22, height: 22)
                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(entry.url.lastPathComponent)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    Text(entry.url.deletingLastPathComponent().path)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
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
                            .onTapGesture {
                                if entry.exists && !entry.isDirectory {
                                    appState.selectedSubFilePath = entry.url.path
                                    appState.previewByteLimit = BoundedPreviewLoader.chunkBudgetBytes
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
                Button("加载 +64 KB") {
                    appState.loadMorePreviewChunk()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else if let fileURL {
                Button("访达定位") {
                    NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.10))
    }

    private var previewFooter: some View {
        HStack {
            if let item = appState.selectedItem {
                if let appName = item.sourceAppName {
                    Text("来源：\(appName)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if let ocr = item.ocrText, !ocr.isEmpty {
                    Button("复制图中 OCR 文字") {
                        PasteService.writePlainText(ocr, monitor: appState.monitor)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            Spacer()
            Button("粘贴 (↵)") {
                appState.confirmSelection(asPlainTextOnly: false)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
