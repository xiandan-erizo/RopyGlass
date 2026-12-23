import AppKit
import Foundation
import Observation
import ServiceManagement
import SwiftUI

enum ClearHistoryAction: String, Identifiable, Equatable {
    case regular
    case all
    var id: String { rawValue }
}

@MainActor
@Observable
final class AppState {
    let database: ClipDatabase
    var monitor: ClipboardMonitor?

    // Query & View State
    var items: [ClipItem] = []
    var selectedID: Int64?
    var searchQuery: String = "" {
        didSet { guard oldValue != searchQuery else { return }; reloadItems(resetSelection: true) }
    }
    var activeFilter: ClipFilter = .all {
        didSet { guard oldValue != activeFilter else { return }; reloadItems(resetSelection: true) }
    }
    var favoritesOnly: Bool = false {
        didSet { guard oldValue != favoritesOnly else { return }; reloadItems(resetSelection: true) }
    }
    var caseSensitive: Bool = false {
        didSet { guard oldValue != caseSensitive else { return }; reloadItems(resetSelection: true) }
    }
    var wholeWord: Bool = false {
        didSet { guard oldValue != wholeWord else { return }; reloadItems(resetSelection: true) }
    }
    var layoutStyle: LayoutStyle = .list

    // Slide-out Preview, Settings & Inline Editor
    var isPanelPresented: Bool = false
    var isPreviewOpen: Bool = false {
        didSet {
            guard oldValue != isPreviewOpen else { return }
            syncPreviewPresentation()
            refreshBoundedPreview()
        }
    }
    var isPreviewMounted: Bool = false
    var isPreviewRevealed: Bool = false
    private var previewTransitionTask: Task<Void, Never>?

    var isShowingSettings: Bool = false {
        didSet {
            guard oldValue != isShowingSettings else { return }
            if !isShowingSettings {
                pendingClearAction = nil
            }
            syncPreviewPresentation()
        }
    }
    var pendingClearAction: ClearHistoryAction?
    var suppressAutoHide: Bool = false
    var previewByteLimit: Int = BoundedPreviewLoader.chunkBudgetBytes
    var selectedSubFilePath: String?
    var currentPreview: BoundedPreviewResult = .unavailable(reason: "未选择记录")
    var isEditingText: Bool = false
    var editingDraft: String = ""

    // Preferences
    var useMultiIslandLayout: Bool = true {
        didSet {
            UserDefaults.standard.set(useMultiIslandLayout, forKey: "useMultiIslandLayout")
            onShellStyleChanged?(useMultiIslandLayout)
        }
    }
    var useClearGlassStyle: Bool = false {
        didSet {
            UserDefaults.standard.set(useClearGlassStyle, forKey: "useClearGlassStyle")
        }
    }
    var glassBackdropStyle: NSGlassEffectView.Style {
        useClearGlassStyle ? .clear : .regular
    }
    var isWindowPinned: Bool = false
    var isRecordingPaused: Bool = false
    var maxRegularRecords: Int = 300 {
        didSet {
            UserDefaults.standard.set(maxRegularRecords, forKey: "maxRegularRecords")
            database.trimOverflow(maxRegularRecords: maxRegularRecords)
            reloadItems(resetSelection: false)
        }
    }
    var hotKey: HotKeyCombo = .load() {
        didSet {
            hotKey.save()
            onHotKeyChanged?(hotKey)
        }
    }
    /// 0 = 屏幕居中, 1 = 鼠标所在位置, 2 = 上次位置
    var panelPositionMode: Int = UserDefaults.standard.integer(forKey: "panelPositionMode") {
        didSet { UserDefaults.standard.set(panelPositionMode, forKey: "panelPositionMode") }
    }
    var showMenuBarIcon: Bool = UserDefaults.standard.object(forKey: "showMenuBarIcon") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showMenuBarIcon, forKey: "showMenuBarIcon")
            onMenuBarVisibilityChanged?(showMenuBarIcon)
        }
    }
    var onMenuBarVisibilityChanged: ((Bool) -> Void)?
    var ignoredBundleIDs: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(Array(ignoredBundleIDs), forKey: "ignoredBundleIDs")
        }
    }

    // Window coordination hooks
    var onRequestClosePanel: (() -> Void)?
    var onRequestFocusPanel: (() -> Void)?
    var onPreviewVisibilityChanged: ((Bool) -> Void)?
    var onHotKeyChanged: ((HotKeyCombo) -> Void)?
    var onShellStyleChanged: ((Bool) -> Void)?

    init(database: ClipDatabase) {
        self.database = database
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "useMultiIslandLayout") != nil {
            self.useMultiIslandLayout = defaults.bool(forKey: "useMultiIslandLayout")
        }
        if defaults.object(forKey: "useClearGlassStyle") != nil {
            self.useClearGlassStyle = defaults.bool(forKey: "useClearGlassStyle")
        }
        let savedMax = defaults.integer(forKey: "maxRegularRecords")
        if savedMax >= 20 {
            self.maxRegularRecords = savedMax
        }
        if let savedIgnored = defaults.stringArray(forKey: "ignoredBundleIDs") {
            self.ignoredBundleIDs = Set(savedIgnored)
        }
        reloadItems(resetSelection: true)
    }

    var selectedItem: ClipItem? {
        guard let selectedID else { return items.first }
        return items.first(where: { $0.id == selectedID }) ?? items.first
    }

    @discardableResult
    func ingestCapture(_ payload: NewClipPayload) -> (id: Int64, inserted: Bool)? {
        guard let result = try? database.upsert(payload, maxRegularRecords: maxRegularRecords) else {
            return nil
        }
        reloadItems(resetSelection: false)
        return result
    }

    func prepareForDisplay() {
        if favoritesOnly {
            favoritesOnly = false // triggers reloadItems(resetSelection: true) via didSet
        } else {
            reloadItems(resetSelection: true)
        }
        let shouldShowPreview = isPreviewOpen && !isShowingSettings
        previewTransitionTask?.cancel()
        isPreviewMounted = shouldShowPreview
        isPreviewRevealed = shouldShowPreview
    }

    private func syncPreviewPresentation() {
        previewTransitionTask?.cancel()
        let shouldShow = isPreviewOpen && !isShowingSettings

        if shouldShow {
            onPreviewVisibilityChanged?(true)
            if !isPreviewMounted {
                isPreviewRevealed = false
                isPreviewMounted = true
            }
            previewTransitionTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, !Task.isCancelled, self.isPreviewOpen, !self.isShowingSettings else { return }
                withAnimation(.spring(response: 0.27, dampingFraction: 0.84)) {
                    self.isPreviewRevealed = true
                }
            }
        } else if isShowingSettings {
            isPreviewRevealed = false
            isPreviewMounted = false
            onPreviewVisibilityChanged?(false)
        } else if isPreviewMounted {
            withAnimation(.easeIn(duration: 0.13)) {
                isPreviewRevealed = false
            }
            previewTransitionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(145))
                guard let self, !Task.isCancelled, (!self.isPreviewOpen || self.isShowingSettings) else { return }
                self.isPreviewMounted = false
                self.onPreviewVisibilityChanged?(false)
            }
        } else {
            onPreviewVisibilityChanged?(false)
        }
    }

    func attachOCRResult(clipID: Int64, text: String) {
        database.updateOCRText(clipID: clipID, ocrText: text)
        reloadItems(resetSelection: false)
    }

    func reloadItems(resetSelection: Bool, refreshPreview: Bool = true) {
        let criteria = SearchCriteria(
            query: searchQuery,
            filter: activeFilter,
            favoritesOnly: favoritesOnly,
            caseSensitive: caseSensitive,
            wholeWord: wholeWord,
            limit: maxRegularRecords + 100
        )
        items = database.fetchClips(criteria)
        if resetSelection || selectedID == nil || !items.contains(where: { $0.id == selectedID }) {
            selectedID = items.first?.id
        }
        previewByteLimit = BoundedPreviewLoader.chunkBudgetBytes
        selectedSubFilePath = nil
        isEditingText = false
        if refreshPreview {
            refreshBoundedPreview()
        }
    }

    func select(_ item: ClipItem) {
        guard selectedID != item.id else { return }
        selectedID = item.id
        previewByteLimit = BoundedPreviewLoader.chunkBudgetBytes
        selectedSubFilePath = nil
        isEditingText = false
        refreshBoundedPreview()
    }

    func moveSelection(delta: Int) {
        guard !items.isEmpty else { return }
        let currentIdx = items.firstIndex(where: { $0.id == selectedID }) ?? 0
        let nextIdx = max(0, min(items.count - 1, currentIdx + delta))
        select(items[nextIdx])
    }

    func loadMorePreviewChunk() {
        previewByteLimit += BoundedPreviewLoader.chunkBudgetBytes
        refreshBoundedPreview()
    }

    func refreshBoundedPreview() {
        guard isPreviewOpen else { return }
        guard let item = selectedItem else {
            currentPreview = .unavailable(reason: "未选择记录")
            return
        }
        switch item.kind {
        case .image:
            if let sidecar = item.sidecarFilename {
                let url = database.sidecarURL(for: sidecar)
                currentPreview = .quickLookFile(url: url, fileSize: item.byteSize, modifiedAt: item.lastCopiedAt)
            } else {
                currentPreview = .unavailable(reason: "图片缓存文件不存在")
            }
        case .file:
            let paths = item.filePaths
            let limit = previewByteLimit
            let chosenPath = selectedSubFilePath
            Task.detached(priority: .userInitiated) {
                let result = BoundedPreviewLoader.loadFileClip(paths: paths, selectedPath: chosenPath, upToBytes: limit)
                await MainActor.run { [weak self] in
                    guard let self, self.selectedItem?.id == item.id else { return }
                    self.currentPreview = result
                }
            }
        case .text, .richText, .code, .color:
            currentPreview = BoundedPreviewLoader.loadDatabaseText(
                database: database,
                item: item,
                upToBytes: previewByteLimit
            )
        }
    }

    func confirmSelection(asPlainTextOnly: Bool = false, indexOverride: Int? = nil) {
        let target: ClipItem?
        if let idx = indexOverride, items.indices.contains(idx) {
            target = items[idx]
        } else {
            target = selectedItem
        }

        guard let item = target else { return }
        PasteService.writeToPasteboard(
            item: item,
            database: database,
            asPlainTextOnly: asPlainTextOnly,
            monitor: monitor
        )

        if !isWindowPinned {
            onRequestClosePanel?()
        }
    }

    func togglePin(_ item: ClipItem) {
        database.setPinned(clipID: item.id, pinned: !item.isPinned)
        reloadItems(resetSelection: false)
    }

    func toggleFavorite(_ item: ClipItem) {
        database.setFavorite(clipID: item.id, favorite: !item.isFavorite)
        reloadItems(resetSelection: false)
    }

    func deleteSelectedOrItem(_ item: ClipItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        let idx = items.firstIndex(where: { $0.id == target.id }) ?? 0
        database.deleteClip(clipID: target.id)
        reloadItems(resetSelection: false, refreshPreview: false)
        if !items.isEmpty {
            let clamped = min(idx, items.count - 1)
            selectedID = items[clamped].id
        }
        refreshBoundedPreview()
    }

    func saveInlineEdit() {
        guard let item = selectedItem, isEditingText else { return }
        database.updateEditedText(clipID: item.id, newText: editingDraft)
        isEditingText = false
        reloadItems(resetSelection: false)
    }

    var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        if enabled {
            try? SMAppService.mainApp.register()
        } else {
            try? SMAppService.mainApp.unregister()
        }
    }
}
