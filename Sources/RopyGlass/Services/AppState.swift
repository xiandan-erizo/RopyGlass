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
    private let defaults: UserDefaults
    var monitor: ClipboardMonitor?
    private let writer = DispatchQueue(label: "com.ropy.glass.history", qos: .userInitiated)
    private var pendingChanges = 0
    private var panelActive = false
    private var pendingConfirm: (plainOnly: Bool, index: Int?, changeCount: Int)?
    private(set) var isUpdatingList = false
    var errorMessage: String?
    var errorRequiresFullDiskAccess: Bool = false
    var errorFallbackPaths: [String]? = nil

    // Query & View State
    var items: [ClipItem] = [] {
        didSet {
            var map: [Int64: Int] = Dictionary(minimumCapacity: items.count)
            for (idx, item) in items.enumerated() { map[item.id] = idx }
            itemIndexByID = map
        }
    }
    @ObservationIgnored private var itemIndexByID: [Int64: Int] = [:]
    var selectedID: Int64?
    var keyboardScrollTrigger: Int = 0
    var searchQuery: String = "" {
        didSet { guard oldValue != searchQuery else { return }; reloadItems(resetSelection: true, debounceMs: 80) }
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
            if !isPreviewOpen {
                releaseHoverPreview()
                hoverID = nil
                pointerOverPreview = false
                resetSelectionState(keepPreview: isPreviewMounted && !isShowingSettings)
            }
            syncPreviewPresentation()
            if isPreviewOpen { refreshBoundedPreview() }
        }
    }
    var isPreviewMounted: Bool = false
    var isPreviewRevealed: Bool = false
    var previewOnLeadingSide: Bool = false
    private var previewTransitionTask: Task<Void, Never>?
    @ObservationIgnored private(set) var reloadTask: Task<Void, Never>?
    @ObservationIgnored private(set) var previewTask: Task<Void, Never>?
    @ObservationIgnored private(set) var pasteTask: Task<Void, Never>?
    @ObservationIgnored private(set) var hoverTask: Task<Void, Never>?
    @ObservationIgnored private(set) var hoverDismissTask: Task<Void, Never>?
    @ObservationIgnored private var hoverID: Int64?
    @ObservationIgnored private var hoverOwnsPreview = false
    @ObservationIgnored private var pointerOverPreview = false
    @ObservationIgnored private var editTask: Task<Void, Never>?
    @ObservationIgnored private var idleCleanupTask: Task<Void, Never>?

    var isShowingSettings: Bool = false {
        didSet {
            guard oldValue != isShowingSettings else { return }
            if !isShowingSettings {
                pendingClearAction = nil
            } else {
                hoverTask?.cancel()
                pasteTask?.cancel()
                isPreviewOpen = false
                pendingConfirm = nil
            }
            syncPreviewPresentation()
        }
    }
    var pendingClearAction: ClearHistoryAction?
    private var isSelectingIgnoredApp: Bool = false
    private var filePasteSuppressionCount: Int = 0
    var suppressAutoHide: Bool {
        get { isSelectingIgnoredApp || filePasteSuppressionCount > 0 }
        set { isSelectingIgnoredApp = newValue }
    }
    var selectedSubFilePath: String?
    var currentPreview: BoundedPreviewResult = .unavailable(reason: "未选择记录")
    var isEditingText: Bool = false
    var editingDraft: String = ""

    // Preferences
    var useMultiIslandLayout: Bool {
        didSet {
            defaults.set(useMultiIslandLayout, forKey: "useMultiIslandLayout")
            onShellStyleChanged?(useMultiIslandLayout)
        }
    }
    var useClearGlassStyle: Bool {
        didSet {
            defaults.set(useClearGlassStyle, forKey: "useClearGlassStyle")
        }
    }
    var glassBackdropStyle: NSGlassEffectView.Style {
        useClearGlassStyle ? .clear : .regular
    }
    var isWindowPinned: Bool = false
    var isRecordingPaused: Bool = false
    var maxRegularRecords: Int {
        didSet {
            guard oldValue != maxRegularRecords else { return }
            defaults.set(maxRegularRecords, forKey: "maxRegularRecords")
            let cap = maxRegularRecords
            enqueueWrite({ try $0.trimOverflow(maxRegularRecords: cap) }, changingList: true)
        }
    }
    var hotKey: HotKeyCombo = .load() {
        didSet {
            hotKey.save()
            onHotKeyChanged?(hotKey)
        }
    }
    /// 0 = 屏幕居中, 1 = 鼠标所在位置, 2 = 上次位置
    var panelPositionMode: Int {
        didSet { defaults.set(panelPositionMode, forKey: "panelPositionMode") }
    }
    var showMenuBarIcon: Bool {
        didSet {
            defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon")
            onMenuBarVisibilityChanged?(showMenuBarIcon)
        }
    }
    var onMenuBarVisibilityChanged: ((Bool) -> Void)?
    var ignoredBundleIDs: Set<String> {
        didSet {
            defaults.set(Array(ignoredBundleIDs), forKey: "ignoredBundleIDs")
        }
    }

    // Window coordination hooks
    var onRequestClosePanel: (() -> Void)?
    var onRequestFocusPanel: (() -> Void)?
    var onPreviewVisibilityChanged: ((Bool) -> Void)?
    var onHotKeyChanged: ((HotKeyCombo) -> Void)?
    var onShellStyleChanged: ((Bool) -> Void)?

    init(database: ClipDatabase, defaults: UserDefaults = .standard) {
        self.database = database
        self.defaults = defaults
        useMultiIslandLayout = defaults.object(forKey: "useMultiIslandLayout") as? Bool ?? true
        useClearGlassStyle = defaults.bool(forKey: "useClearGlassStyle")
        showMenuBarIcon = defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true
        panelPositionMode = defaults.integer(forKey: "panelPositionMode")
        ignoredBundleIDs = Set(defaults.stringArray(forKey: "ignoredBundleIDs") ?? [])
        let savedMax = defaults.integer(forKey: "maxRegularRecords")
        maxRegularRecords = (20...2000).contains(savedMax) ? savedMax : 300
    }

    var selectedItem: ClipItem? {
        guard let selectedID, let idx = itemIndexByID[selectedID], items.indices.contains(idx) else { return nil }
        return items[idx]
    }

    func index(of clipID: Int64) -> Int? {
        itemIndexByID[clipID]
    }

    /// Submit synchronously in event order, including the expensive part of a capture.
    /// A clear is a barrier between the copies before and after the user's confirmation.
    func enqueueWrite<T>(_ work: @escaping @Sendable (ClipDatabase) throws -> T, changingList: Bool = false,
                         then: @escaping @MainActor (T) -> Void = { _ in }) {
        if changingList {
            pendingChanges += 1
            isUpdatingList = true
            pendingConfirm = nil
            pasteTask?.cancel()
            reloadTask?.cancel()
            hoverTask?.cancel()
            editTask?.cancel()
        }
        let db = database
        writer.async { [weak self] in
            let result = Result { try work(db) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if changingList { self.pendingChanges -= 1 }
                switch result {
                case .success(let value): then(value)
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
                if self.panelActive, self.pendingChanges == 0 { self.reloadItems(resetSelection: false) }
            }
        }
    }

    func afterPendingWrites(_ completion: @escaping @MainActor () -> Void) {
        writer.async { DispatchQueue.main.async { completion() } }
    }

    func clearHistory(_ action: ClearHistoryAction) {
        pendingClearAction = nil
        monitor?.skipCurrentContents()
        resetSelectionState()
        items = []
        selectedID = nil
        ImageCache.preview.clear()
        ImageCache.thumbnail.clear()
        enqueueWrite({ try $0.clearHistory(action) }, changingList: true)
    }

    func clearError() {
        errorMessage = nil
        errorRequiresFullDiskAccess = false
        errorFallbackPaths = nil
    }

    func presentError(_ error: Error) {
        errorMessage = error.localizedDescription
        switch error {
        case HistoryError.filePermissionDenied(let paths, _):
            errorRequiresFullDiskAccess = true
            errorFallbackPaths = paths
        case HistoryError.fileMissing(_, let paths), HistoryError.fileUnavailable(_, let paths):
            errorRequiresFullDiskAccess = false
            errorFallbackPaths = paths
        default:
            errorRequiresFullDiskAccess = false
            errorFallbackPaths = nil
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func copyFallbackPaths() {
        guard let paths = errorFallbackPaths, !paths.isEmpty else { return }
        PasteService.writePlainText(paths.joined(separator: "\n"), monitor: monitor)
        clearError()
        if !isWindowPinned { onRequestClosePanel?() }
    }

    func prepareForDisplay() {
        idleCleanupTask?.cancel()
        idleCleanupTask = nil
        panelActive = true
        clearError()
        if favoritesOnly {
            favoritesOnly = false // triggers reloadItems(resetSelection: true) via didSet
        } else {
            reloadItems(resetSelection: true)
        }
        // Always start fresh without auto-opening preview for the default first clip.
        previewTransitionTask?.cancel()
        isPreviewMounted = false
        isPreviewRevealed = false
        isPreviewOpen = false
    }

    func willHidePanel() {
        panelActive = false
        clearError()
        reloadTask?.cancel()
        pasteTask?.cancel()
        releaseHoverPreview()
        previewTask?.cancel()
        editTask?.cancel()
        pendingConfirm = nil
        scheduleIdleCleanup()
    }

    private func scheduleIdleCleanup() {
        idleCleanupTask?.cancel()
        let db = database
        let queue = writer
        idleCleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled, !self.panelActive else { return }
            ImageCache.thumbnail.clear()
            queue.async { db.checkpointIfNeeded() }
        }
    }

    func resetPreviewOnHide() {
        resetSelectionState()
        previewTransitionTask?.cancel()
        isPreviewMounted = false
        isPreviewRevealed = false
        isPreviewOpen = false
        ImageCache.preview.clear()
    }

    private func resetSelectionState(keepPreview: Bool = false) {
        hoverTask?.cancel()
        previewTask?.cancel()
        editTask?.cancel()
        if !keepPreview { currentPreview = .unavailable(reason: "未选择记录") }
        selectedSubFilePath = nil
        isEditingText = false
        editingDraft = ""
    }

    func handleHoverPreview(for item: ClipItem, index: Int, hovering: Bool) {
        if !hovering {
            guard hoverID == item.id else { return }
            hoverID = nil
            hoverTask?.cancel()
            scheduleHoverDismissal()
            return
        }
        hoverTask?.cancel()
        guard panelActive, !isUpdatingList, !isShowingSettings, !isEditingText, index != 0 || isPreviewOpen else { return }
        hoverDismissTask?.cancel()
        hoverID = item.id
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(45))
            guard let self, !Task.isCancelled, self.panelActive, !self.isEditingText,
                  self.hoverID == item.id, self.items.indices.contains(index), self.items[index].id == item.id else { return }
            self.select(item)
            if !self.isPreviewOpen {
                self.hoverOwnsPreview = true
                self.isPreviewOpen = true
            }
        }
    }

    func handlePreviewHover(_ hovering: Bool) {
        pointerOverPreview = hovering
        if hovering { hoverDismissTask?.cancel() }
        else { scheduleHoverDismissal() }
    }

    private func releaseHoverPreview() {
        hoverTask?.cancel()
        hoverDismissTask?.cancel()
        hoverOwnsPreview = false
    }

    private func scheduleHoverDismissal() {
        guard hoverOwnsPreview, hoverID == nil, !pointerOverPreview else { return }
        hoverDismissTask?.cancel()
        hoverDismissTask = Task { [weak self] in
            // Allow crossing the transparent gap between the list and either preview edge.
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled, self.hoverOwnsPreview, self.hoverID == nil,
                  !self.pointerOverPreview, !self.isEditingText else { return }
            self.isPreviewOpen = false
        }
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
                self.currentPreview = .unavailable(reason: "未选择记录")
                self.onPreviewVisibilityChanged?(false)
            }
        } else {
            onPreviewVisibilityChanged?(false)
        }
    }

    private func reloadItems(resetSelection: Bool, debounceMs: Int = 0) {
        reloadTask?.cancel()
        if resetSelection {
            isUpdatingList = true
            pendingConfirm = nil
            pasteTask?.cancel()
            resetSelectionState()
            selectedID = nil
        }
        guard panelActive, pendingChanges == 0 else { return }
        let criteria = SearchCriteria(
            query: searchQuery,
            filter: activeFilter,
            favoritesOnly: favoritesOnly,
            caseSensitive: caseSensitive,
            wholeWord: wholeWord,
            limit: maxRegularRecords + 100
        )
        let db = database

        reloadTask = Task { [weak self] in
            let fetched: [ClipItem]
            do {
                if debounceMs > 0 { try await Task.sleep(for: .milliseconds(debounceMs)) }
                fetched = try await Self.search(db, criteria: criteria)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.pendingConfirm = nil
                self.isUpdatingList = false
                self.items = []
                self.selectedID = nil
                self.resetSelectionState()
                self.errorMessage = error.localizedDescription
                return
            }
            guard let self, !Task.isCancelled, self.panelActive else { return }
            let previous = self.selectedItem
            self.items = fetched
            if self.selectedItem == nil {
                self.selectedID = fetched.first?.id
            }
            self.isUpdatingList = false
            if self.selectedID != previous?.id || self.selectedItem?.contentHash != previous?.contentHash {
                self.resetSelectionState()
                self.refreshBoundedPreview()
            }
            if let request = self.pendingConfirm {
                self.pendingConfirm = nil
                if self.pasteboard.changeCount == request.changeCount {
                    self.confirmSelection(asPlainTextOnly: request.plainOnly, indexOverride: request.index)
                }
            }
        }
    }

    @concurrent private static func search(_ db: ClipDatabase, criteria: SearchCriteria) async throws -> [ClipItem] {
        try db.fetchClips(criteria)
    }

    func select(_ item: ClipItem) {
        guard !isUpdatingList, selectedID != item.id else { return }
        resetSelectionState()
        selectedID = item.id
        refreshBoundedPreview()
    }

    func moveSelection(delta: Int) {
        guard !isUpdatingList, !isEditingText, !items.isEmpty else { return }
        releaseHoverPreview()
        let currentIdx = items.firstIndex(where: { $0.id == selectedID }) ?? 0
        let nextIdx = max(0, min(items.count - 1, currentIdx + delta))
        select(items[nextIdx])
        keyboardScrollTrigger &+= 1
        if nextIdx > 0 && !isPreviewOpen {
            isPreviewOpen = true
        }
    }

    func loadMorePreviewChunk() {
        guard case .boundedText(let text) = currentPreview, text.hasMore else { return }
        refreshBoundedPreview(continuing: text)
    }

    func refreshBoundedPreview(continuing previous: TextPreview? = nil) {
        previewTask?.cancel()
        guard isPreviewOpen else { return }
        guard let item = selectedItem else {
            currentPreview = .unavailable(reason: "未选择记录")
            return
        }
        if previous == nil { currentPreview = .loading }
        let chosenPath = selectedSubFilePath
        let db = database
        previewTask = Task { [weak self] in
            do {
                let result = try await BoundedPreviewLoader.load(database: db, item: item, selectedPath: chosenPath, previous: previous)
                guard let self, !Task.isCancelled, self.selectedID == item.id else { return }
                self.currentPreview = result
            } catch {
                guard !Task.isCancelled else { return }
                self?.currentPreview = .unavailable(reason: error.localizedDescription)
            }
        }
    }

    private var pasteboard: NSPasteboard { monitor?.pasteboard ?? .general }

    func confirmSelection(asPlainTextOnly: Bool = false, indexOverride: Int? = nil, clickedID: Int64? = nil) {
        guard panelActive, !isShowingSettings, !isEditingText, pendingChanges == 0 else { return }
        let count = pasteboard.changeCount
        if isUpdatingList {
            if clickedID == nil { pendingConfirm = (asPlainTextOnly, indexOverride, count) }
            return
        }
        let target: ClipItem?
        if let id = clickedID { target = items.first { $0.id == id } }
        else if let idx = indexOverride { target = items.indices.contains(idx) ? items[idx] : nil }
        else { target = selectedItem }
        guard let item = target else { return }
        clearError()
        pasteTask?.cancel()
        let db = database
        let holdPanelForFileAccess = item.kind == .file && !asPlainTextOnly
        if holdPanelForFileAccess { filePasteSuppressionCount += 1 }
        pasteTask = Task { [weak self] in
            defer {
                if holdPanelForFileAccess { self?.filePasteSuppressionCount -= 1 }
            }
            do {
                let prepared = try await PasteService.prepare(item: item, database: db, plainOnly: asPlainTextOnly)
                guard let self, !Task.isCancelled, self.panelActive, self.pasteboard.changeCount == count else { return }
                try PasteService.publish(prepared, monitor: self.monitor)
                if !self.isWindowPinned { self.onRequestClosePanel?() }
            } catch {
                if !Task.isCancelled { self?.presentError(error) }
            }
        }
    }

    func togglePin(_ item: ClipItem) {
        guard !isUpdatingList else { return }
        enqueueWrite({ try $0.setPinned(clipID: item.id, pinned: !item.isPinned) }, changingList: true)
    }

    func toggleFavorite(_ item: ClipItem) {
        guard !isUpdatingList else { return }
        enqueueWrite({ try $0.setFavorite(clipID: item.id, favorite: !item.isFavorite) }, changingList: true)
    }

    func revealInFinder(_ item: ClipItem) {
        guard item.kind == .file, !item.filePaths.isEmpty else { return }
        let urls = item.filePaths.map { ClipFile.url($0) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        if !isWindowPinned { onRequestClosePanel?() }
    }

    func deleteSelectedOrItem(_ item: ClipItem? = nil) {
        guard !isUpdatingList, !isEditingText, let target = item ?? selectedItem,
              let idx = items.firstIndex(where: { $0.id == target.id }) else { return }
        let next = items.indices.contains(idx + 1) ? items[idx + 1].id : (idx > 0 ? items[idx - 1].id : nil)
        enqueueWrite({ try $0.deleteClip(clipID: target.id) }, changingList: true, then: { [weak self] _ in
            guard let self, self.selectedID == target.id else { return }
            self.resetSelectionState()
            self.selectedID = next
            self.refreshBoundedPreview()
        })
    }

    func beginInlineEdit(_ item: ClipItem) {
        guard !isUpdatingList, item.id == selectedID, item.byteSize <= ClipDatabase.inlineTextThresholdBytes else { return }
        releaseHoverPreview()
        editTask?.cancel()
        let db = database
        editTask = Task { [weak self] in
            do {
                let text = try await Self.readDraft(db, id: item.id)
                guard let self, !Task.isCancelled, self.selectedID == item.id, self.isPreviewOpen else { return }
                self.editingDraft = text
                self.isEditingText = true
            } catch {
                if !Task.isCancelled { self?.errorMessage = error.localizedDescription }
            }
        }
    }

    @concurrent private static func readDraft(_ db: ClipDatabase, id: Int64) async throws -> String {
        try db.fetchFullPlainText(clipID: id)
    }

    func saveInlineEdit() {
        guard !isUpdatingList, let item = selectedItem, isEditingText else { return }
        let text = editingDraft
        enqueueWrite({ try $0.updateEditedText(clipID: item.id, newText: text) }, changingList: true, then: { [weak self] id in
            guard let self, self.selectedID == item.id else { return }
            self.isEditingText = false
            self.editingDraft = ""
            self.selectedID = id
            self.refreshBoundedPreview()
        })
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
