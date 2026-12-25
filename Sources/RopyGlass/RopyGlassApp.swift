import AppKit
import SwiftUI

@main
@MainActor
struct RopyGlassMain {
    private static let delegate = AppDelegate()

    static func main() {
        if CommandLine.arguments.contains("--ocr-worker") {
            OCRWorkerMain.run()
            return
        }
        let app = NSApplication.shared
        app.delegate = Self.delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var panel: FloatingGlassPanel?
    private var appState: AppState?
    private var hotKeyManager: GlobalHotKeyManager?
    private var localKeyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let database = try? ClipDatabase() else {
            NSApp.terminate(nil)
            return
        }

        let state = AppState(database: database)
        let monitor = ClipboardMonitor(appState: state)
        state.monitor = monitor
        self.appState = state

        let floatingPanel = FloatingGlassPanel(appState: state) {
            MainPanelView(appState: state)
        }
        self.panel = floatingPanel

        state.onRequestClosePanel = { [weak floatingPanel] in
            floatingPanel?.hidePanel()
        }
        state.onRequestFocusPanel = { [weak floatingPanel] in
            floatingPanel?.focusPanel()
        }
        state.onPreviewVisibilityChanged = { [weak floatingPanel] expanded in
            floatingPanel?.setPreviewExpanded(expanded)
        }
        state.onShellStyleChanged = { [weak floatingPanel] multiIsland in
            floatingPanel?.updateShellShadowMode(multiIsland: multiIsland)
        }

        let hk = GlobalHotKeyManager { [weak floatingPanel] in
            floatingPanel?.togglePanel()
        }
        hk.register(combo: state.hotKey)
        state.onHotKeyChanged = { [weak hk] newPreset in
            hk?.register(combo: newPreset)
        }
        self.hotKeyManager = hk

        installPanelCommandShortcuts()
        if state.showMenuBarIcon { setupMenuBarItem() }
        state.onMenuBarVisibilityChanged = { [weak self] show in
            guard let self else { return }
            if show {
                if self.statusItem == nil { self.setupMenuBarItem() }
            } else if let item = self.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                self.statusItem = nil
            }
        }
        monitor.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.showPanel()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        appState?.monitor?.stop()
        appState?.monitor?.shutdownOCRWorker()
        guard let appState else { return .terminateNow }
        appState.afterPendingWrites { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "RopyGlass")
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.target = self
        }
        self.statusItem = item
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            panel?.togglePanel()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.option) {
            let menu = NSMenu()
            menu.addItem(withTitle: "打开 RopyGlass", action: #selector(openPanelFromMenu), keyEquivalent: "")
            let pauseTitle = (appState?.isRecordingPaused ?? false) ? "恢复剪贴板记录" : "暂停剪贴板记录"
            menu.addItem(withTitle: pauseTitle, action: #selector(togglePauseFromMenu), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "退出 RopyGlass", action: #selector(quitApp), keyEquivalent: "q")
            menu.items.forEach { $0.target = self }
            statusItem?.menu = menu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            panel?.togglePanel()
        }
    }

    @objc private func openPanelFromMenu() {
        panel?.showPanel()
    }

    @objc private func togglePauseFromMenu() {
        appState?.isRecordingPaused.toggle()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    /// Intercept Cmd+1..9, Cmd+P (Pin), Cmd+F (Favorite), and Cmd+Delete inside the floating panel.
    private func installPanelCommandShortcuts() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let panel = self.panel,
                  panel.isKeyWindow,
                  let state = self.appState,
                  !state.isShowingSettings, !state.isEditingText else {
                return event
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            if flags == [.command], let chars = event.charactersIgnoringModifiers {
                if let digit = chars.first?.wholeNumberValue, (1...9).contains(digit) {
                    state.confirmSelection(asPlainTextOnly: false, indexOverride: digit - 1)
                    return nil
                }
                switch chars.lowercased() {
                case "p":
                    if let selected = state.selectedItem { state.togglePin(selected) }
                    return nil
                case "f":
                    if let selected = state.selectedItem { state.toggleFavorite(selected) }
                    return nil
                case "r":
                    if let selected = state.selectedItem, selected.kind == .file {
                        state.revealInFinder(selected)
                        return nil
                    }
                default:
                    break
                }
            }

            // Cmd + Delete (keyCode 51) deletes selected record
            if flags == [.command], event.keyCode == 51 {
                state.deleteSelectedOrItem()
                return nil
            }

            return event
        }
    }
}
