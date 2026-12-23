import AppKit
import SwiftUI

@MainActor
final class FloatingGlassPanel: NSPanel, NSWindowDelegate {
    /// 22pt transparent breathing margin around islands so per-island drop shadows never clip at NSPanel bounds.
    static let shadowMargin: CGFloat = 22
    static let islandGap: CGFloat = 14
    static let historyIslandWidth: CGFloat = 430
    static let previewIslandWidth: CGFloat = 400

    static var baseWidth: CGFloat { historyIslandWidth + shadowMargin * 2 }
    static var expandedWidth: CGFloat { historyIslandWidth + islandGap + previewIslandWidth + shadowMargin * 2 }
    static let defaultHeight: CGFloat = 614
    static let islandCornerRadius: CGFloat = 22

    private let appState: AppState
    private var hideTask: Task<Void, Never>?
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
        appState.prepareForDisplay()

        let targetWidth = (appState.isPreviewOpen && !appState.isShowingSettings) ? Self.expandedWidth : Self.baseWidth
        let mouseScreen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        if let visible = mouseScreen?.visibleFrame {
            var x = visible.midX - targetWidth / 2
            var y = visible.midY - frame.height / 2 + 36
            let h = frame.height
            switch appState.panelPositionMode {
            case 1:
                let m = NSEvent.mouseLocation
                x = m.x - targetWidth / 2
                y = m.y - h + 40
            case 2:
                let d = UserDefaults.standard
                if d.object(forKey: "panelLastX") != nil {
                    x = d.double(forKey: "panelLastX")
                    y = d.double(forKey: "panelLastY")
                }
            default: break
            }
            // 保证不超出屏幕可见区域
            let anchor = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: x + 20, y: y + 20)) })?.visibleFrame ?? visible
            x = min(max(x, anchor.minX + 4), max(anchor.minX + 4, anchor.maxX - targetWidth - 4))
            y = min(max(y, anchor.minY + 4), max(anchor.minY + 4, anchor.maxY - h - 4))
            setFrame(NSRect(x: x, y: y, width: targetWidth, height: h), display: true)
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

        var nextFrame = frame
        if let screenFrame = (screen ?? NSScreen.main)?.visibleFrame {
            if nextFrame.minX + targetWidth > screenFrame.maxX - 8 {
                nextFrame.origin.x = max(screenFrame.minX + 8, screenFrame.maxX - targetWidth - 8)
            }
        }
        nextFrame.size.width = targetWidth

        // No animated frame resize: animating a window hosting live glass forces relayout every frame.
        setFrame(nextFrame, display: true)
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
        guard isShown else { return }
        UserDefaults.standard.set(frame.origin.x, forKey: "panelLastX")
        UserDefaults.standard.set(frame.origin.y, forKey: "panelLastY")
    }

    static func clearSavedPosition() {
        UserDefaults.standard.removeObject(forKey: "panelLastX")
        UserDefaults.standard.removeObject(forKey: "panelLastY")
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
