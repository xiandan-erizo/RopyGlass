import AppKit
import Carbon.HIToolbox
import Foundation

struct HotKeyCombo: Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var display: String

    static let `default` = HotKeyCombo(
        keyCode: UInt32(kVK_ANSI_V),
        carbonModifiers: UInt32(cmdKey | shiftKey),
        display: "⇧⌘V"
    )

    static func from(event: NSEvent) -> HotKeyCombo? {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        var text = ""
        if f.contains(.control) { mods |= UInt32(controlKey); text += "⌃" }
        if f.contains(.option) { mods |= UInt32(optionKey); text += "⌥" }
        if f.contains(.shift) { mods |= UInt32(shiftKey); text += "⇧" }
        if f.contains(.command) { mods |= UInt32(cmdKey); text += "⌘" }
        guard mods != 0 else { return nil }
        let special: [UInt16: String] = [
            49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12"
        ]
        let key = special[event.keyCode] ?? (event.charactersIgnoringModifiers?.uppercased() ?? "?")
        return HotKeyCombo(keyCode: UInt32(event.keyCode), carbonModifiers: mods, display: text + key)
    }

    func save() {
        let d = UserDefaults.standard
        d.set(Int(keyCode), forKey: "hotKeyCode")
        d.set(Int(carbonModifiers), forKey: "hotKeyMods")
        d.set(display, forKey: "hotKeyDisplay")
    }

    static func load() -> HotKeyCombo {
        let d = UserDefaults.standard
        guard d.object(forKey: "hotKeyCode") != nil, let disp = d.string(forKey: "hotKeyDisplay") else { return .default }
        return HotKeyCombo(keyCode: UInt32(d.integer(forKey: "hotKeyCode")), carbonModifiers: UInt32(d.integer(forKey: "hotKeyMods")), display: disp)
    }
}

private var activeHotKeyCallback: (() -> Void)?

private func carbonHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    Task { @MainActor in
        activeHotKeyCallback?()
    }
    return noErr
}

@MainActor
final class GlobalHotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    init(onTrigger: @escaping () -> Void) {
        activeHotKeyCallback = onTrigger
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyHandler,
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )
    }

    func register(combo: HotKeyCombo) {
        unregister()
        let hotKeyID = EventHotKeyID(signature: OSType(0x5250_474C), id: 1) // 'RPGL'
        RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }
}
