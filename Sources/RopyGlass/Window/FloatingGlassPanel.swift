import AppKit
import SwiftUI

@MainActor
final class FloatingGlassPanel: NSPanel, NSWindowDelegate {
    /// 22pt transparent breathing margin around islands so per-island drop shadows never clip at NSPanel bounds.
    static let shadowMargin: CGFloat = 22
    static let islandGap: CGFloat = 14
    static let historyIslandWidth: CGFloat = 504
    static let previewIslandWidth: CGFloat = 400

    static var baseWidth: CGFloat { historyIslandWidth + shadowMargin * 2 }
    static var expandedWidth: CGFloat { historyIslandWidth + islandGap + previewIslandWidth + shadowMargin * 2 }
    static let defaultHeight: CGFloat = 598
    static let islandCornerRadius: CGFloat = 22

    private static let savedXKey = "panelLastX"
    private static let savedYKey = "panelLastY"
    private static let savedRelativeXKey = "panelLastRelativeX"
    private static let savedRelativeYKey = "panelLastRelativeY"

    private let appState: AppState
    private var hideTask: Task<Void, Never>?
    private var isAdjustingPreviewFrame: Bool = false
    private var expandedPreviewOnLeadingSide: Bool = false
    var isShown: Bool = false

    init<Content: View>(appState: AppState, @ViewBuilder rootView: () -> Content) {
        self.appState = appState
        let rect = NSRect(x: 0, y: 0, width: Self.baseWidth, height: Self.defaultHeight)

        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )

        self.delegate = self
        self.isFloatingPanel = true
        self.level = .statusBar
        self.collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.isMovableByWindowBackground = true
        self.hidesOnDeactivate = false
        self.isOpaque = false
        self.backgroundColor = .clear
        // Disable outer bounding-box window shadow in De-boxed Multi-Island mode so transparent gaps stay pure!
        self.hasShadow = !appState.useMultiIslandLayout
        self.minSize = NSSize(width: 420, height: 450)


        let hosting = NSHostingView(rootView: rootView())
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.masksToBounds = false
        self.contentView = hosting
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func updateShellShadowMode(multiIsland: Bool) {
        self.hasShadow = !multiIsland
        self.invalidateShadow()
    }

    func togglePanel() {
        if isShown && isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    func showPanel() {
        hideTask?.cancel()
        hideTask = nil

        let wasVisible = isShown && isVisible
        appState.monitor?.pollPasteboard()
        appState.prepareForDisplay()

        let targetWidth = (appState.isPreviewOpen && !appState.isShowingSettings) ? Self.expandedWidth : Self.baseWidth
        let activeScreen = Self.screen(containing: NSEvent.mouseLocation) ?? NSScreen.main
        if let visible = activeScreen?.visibleFrame {
            var x = visible.midX - targetWidth / 2
            var y = visible.midY - frame.height / 2 + 36
            let h = frame.height
            switch appState.panelPositionMode {
            case 1:
                let m = NSEvent.mouseLocation
                x = m.x - targetWidth / 2
                y = m.y - h + 40
            case 2:
                if let relative = savedRelativePosition(for: activeScreen, width: targetWidth, height: h) {
                    let availableX = max(0, visible.width - targetWidth - 8)
                    let availableY = max(0, visible.height - h - 8)
                    x = visible.minX + 4 + availableX * relative.x
                    y = visible.minY + 4 + availableY * relative.y
                }
            default: break
            }
            // 保证不超出屏幕可见区域
            x = min(max(x, visible.minX + 4), max(visible.minX + 4, visible.maxX - targetWidth - 4))
            y = min(max(y, visible.minY + 4), max(visible.minY + 4, visible.maxY - h - 4))
            isAdjustingPreviewFrame = true
            expandedPreviewOnLeadingSide = false
            setFrame(NSRect(x: x, y: y, width: targetWidth, height: h), display: true)
            isAdjustingPreviewFrame = false
        }

        if !wasVisible {
            appState.isPanelPresented = false
        }
        orderFrontRegardless()
        contentView?.layoutSubtreeIfNeeded()
        makeKey()
        isShown = true
        installOutsideClickMonitor()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            guard let self, self.isShown else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                self.appState.isPanelPresented = true
            }
        }
    }

    func hidePanel() {
        guard isShown else { return }
        isShown = false
        appState.willHidePanel()
        removeOutsideClickMonitor()
        hideTask?.cancel()

        withAnimation(.easeOut(duration: 0.11)) {
            appState.isPanelPresented = false
        }

        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled, !self.isShown else { return }
            self.orderOut(nil)
            self.appState.isEditingText = false
            self.appState.pendingClearAction = nil
            self.appState.isShowingSettings = false
            self.appState.resetPreviewOnHide()
        }
    }

    func focusPanel() {
        guard isShown else { return }
        orderFrontRegardless()
        makeKey()
    }

    func setPreviewExpanded(_ expanded: Bool) {
        guard isShown else { return }
        let targetWidth = expanded ? Self.expandedWidth : Self.baseWidth
        guard abs(frame.width - targetWidth) > 2 else { return }

        let screenFrame = (screen ?? NSScreen.main)?.visibleFrame
        var nextFrame = frame

        if expanded {
            let delta = targetWidth - frame.width
            var openOnLeft = false
            if let screenFrame {
                let spaceRight = screenFrame.maxX - frame.maxX
                let spaceLeft = frame.minX - screenFrame.minX
                if spaceRight < delta + 8 && spaceLeft > spaceRight {
                    openOnLeft = true
                }
            }
            appState.previewOnLeadingSide = openOnLeft
            expandedPreviewOnLeadingSide = openOnLeft

            if openOnLeft {
                nextFrame.origin.x -= delta
                if let screenFrame {
                    nextFrame.origin.x = max(screenFrame.minX + 8, nextFrame.origin.x)
                }
            } else if let screenFrame, nextFrame.minX + targetWidth > screenFrame.maxX - 8 {
                nextFrame.origin.x = max(screenFrame.minX + 8, screenFrame.maxX - targetWidth - 8)
            }
            nextFrame.size.width = targetWidth
        } else {
            let delta = frame.width - targetWidth
            if expandedPreviewOnLeadingSide {
                nextFrame.origin.x += delta
            }
            expandedPreviewOnLeadingSide = false
            nextFrame.size.width = targetWidth
            if let screenFrame {
                nextFrame.origin.x = min(max(nextFrame.origin.x, screenFrame.minX + 4), max(screenFrame.minX + 4, screenFrame.maxX - targetWidth - 4))
            }
        }

        // No animated frame resize: animating a window hosting live glass forces relayout every frame.
        isAdjustingPreviewFrame = true
        setFrame(nextFrame, display: true)
        isAdjustingPreviewFrame = false
    }

    private var outsideClickMonitor: Any?

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.isShown,
                      !self.appState.isWindowPinned,
                      !self.appState.suppressAutoHide,
                      self.attachedSheet == nil,
                      NSApp.modalWindow == nil else { return }
                if !self.frame.contains(NSEvent.mouseLocation) { self.hidePanel() }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
    }

    func windowDidMove(_ notification: Notification) {
        guard isShown, !isAdjustingPreviewFrame else { return }
        // Always persist the history list's origin even if dragged while preview is expanded on the left.
        let savedX = expandedPreviewOnLeadingSide
            ? frame.origin.x + (Self.expandedWidth - Self.baseWidth)
            : frame.origin.x
        let savedOrigin = NSPoint(x: savedX, y: frame.origin.y)
        let savedFrame = NSRect(origin: savedOrigin, size: NSSize(width: Self.baseWidth, height: frame.height))
        let panelScreen = Self.screen(for: savedFrame) ?? screen ?? NSScreen.main
        if let visible = panelScreen?.visibleFrame {
            let (relativeX, relativeY) = Self.relativePosition(origin: savedOrigin, visible: visible,
                                                                width: savedFrame.width, height: savedFrame.height)
            let defaults = UserDefaults.standard
            defaults.set(relativeX, forKey: Self.savedRelativeXKey)
            defaults.set(relativeY, forKey: Self.savedRelativeYKey)
            // Keep the old absolute values for rollback compatibility and one-time migration.
            defaults.set(savedOrigin.x, forKey: Self.savedXKey)
            defaults.set(savedOrigin.y, forKey: Self.savedYKey)
        }
    }

    static func clearSavedPosition() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: savedXKey)
        defaults.removeObject(forKey: savedYKey)
        defaults.removeObject(forKey: savedRelativeXKey)
        defaults.removeObject(forKey: savedRelativeYKey)
    }

    private func savedRelativePosition(for activeScreen: NSScreen?, width: CGFloat, height: CGFloat) -> (x: CGFloat, y: CGFloat)? {
        let defaults = UserDefaults.standard
        if let x = defaults.object(forKey: Self.savedRelativeXKey) as? Double,
           let y = defaults.object(forKey: Self.savedRelativeYKey) as? Double,
           x.isFinite, y.isFinite {
            return (x: CGFloat(min(max(x, 0), 1)), y: CGFloat(min(max(y, 0), 1)))
        }

        // Older builds persisted absolute coordinates. Convert them once using the display
        // that contained the old panel, then use the relative position on future displays.
        guard defaults.object(forKey: Self.savedXKey) != nil,
              defaults.object(forKey: Self.savedYKey) != nil else { return nil }
        let oldOrigin = NSPoint(x: defaults.double(forKey: Self.savedXKey), y: defaults.double(forKey: Self.savedYKey))
        let oldFrame = NSRect(origin: oldOrigin, size: NSSize(width: width, height: height))
        let oldScreen = Self.screen(for: oldFrame) ?? activeScreen
        guard let visible = oldScreen?.visibleFrame else { return nil }
        let (relativeX, relativeY) = Self.relativePosition(origin: oldOrigin, visible: visible,
                                                            width: width, height: height)
        defaults.set(Double(relativeX), forKey: Self.savedRelativeXKey)
        defaults.set(Double(relativeY), forKey: Self.savedRelativeYKey)
        return (x: relativeX, y: relativeY)
    }

    private static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    private static func screen(for rect: NSRect) -> NSScreen? {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        return screen(containing: center)
            ?? NSScreen.screens.first { $0.frame.intersects(rect) }
    }

    private static func relativePosition(origin: NSPoint, visible: NSRect, width: CGFloat, height: CGFloat) -> (CGFloat, CGFloat) {
        let minX = visible.minX + 4
        let minY = visible.minY + 4
        let maxX = max(minX, visible.maxX - width - 4)
        let maxY = max(minY, visible.maxY - height - 4)
        let spanX = maxX - minX
        let spanY = maxY - minY
        let relativeX = spanX > 0 ? (origin.x - minX) / spanX : 0.5
        let relativeY = spanY > 0 ? (origin.y - minY) / spanY : 0.5
        return (min(max(relativeX, 0), 1), min(max(relativeY, 0), 1))
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !appState.isWindowPinned,
              !appState.suppressAutoHide,
              attachedSheet == nil,
              NSApp.modalWindow == nil else {
            return
        }
        hidePanel()
    }
}
