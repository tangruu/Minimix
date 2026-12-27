import Cocoa
import Carbon

/// Global shortcuts for the panel and for a few quick actions. The system delivers them, so Minimix never watches the keyboard.
final class HotKey {
    static let panel = HotKey(1, "Panel") { PanelController.shared.toggle() }
    static let actions: [QuickAction: HotKey] = Dictionary(uniqueKeysWithValues: QuickAction.allCases.filter(\.canHaveHotKey).enumerated().map { index, action in
        (action, HotKey(UInt32(index) + 2, "Action." + action.rawValue) { if action.problem == nil { action.run() } })
    })
    private static let forwardID: UInt32 = 100
    private static let reverseID: UInt32 = 101
    static let windows = HotKey(forwardID, "WindowSwitcher") { WindowSwitcher.advance() }
    static var all: [HotKey] { [panel] + actions.values + (WindowSwitcher.enabled ? [windows] : []) }
    var registered: Bool { reference != nil }
    var heldModifiers: NSEvent.ModifierFlags {
        let mask = prefs.integer(forKey: name + "KeyModifiers")
        var flags: NSEvent.ModifierFlags = []
        if mask & cmdKey != 0 { flags.insert(.command) }
        if mask & optionKey != 0 { flags.insert(.option) }
        if mask & controlKey != 0 { flags.insert(.control) }
        return flags
    }
    var reverseRegistered: Bool { reverse != nil }
    private static var handler: EventHandlerRef?
    private static var registrationCount = 0
    private static func releaseUnusedHandler() {
        if registrationCount == 0, let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }

    private let id: UInt32, name: String, run: () -> Void
    private var reference: EventHotKeyRef?
    private var reverse: EventHotKeyRef?
    var title: String? { prefs.string(forKey: name + "KeyTitle") }
    private init(_ id: UInt32, _ name: String, run: @escaping () -> Void) { (self.id, self.name, self.run) = (id, name, run) }

    func restore() {
        guard title != nil else { return }
        if id == Self.forwardID && (!WindowSwitcher.enabled || SessionActivity.shared.paused) { return }
        _ = register(UInt32(prefs.integer(forKey: name + "KeyCode")), UInt32(prefs.integer(forKey: name + "KeyModifiers")))
    }
    /// false when another shortcut or application already uses the keys.
    func set(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        var modifiers = 0, keys = ""
        for (flag, value, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] where flags.contains(flag) {
            modifiers |= value
            keys += symbol
        }
        keys += Self.name(event)
        return save(code: Int(event.keyCode), modifiers: modifiers, keys: keys)
    }
    func useOptionTab() -> Bool {
        save(code: kVK_Tab, modifiers: optionKey, keys: "⌥⇥")
    }
    private func save(code: Int, modifiers: Int, keys: String) -> Bool {
        guard !Self.all.contains(where: { $0 !== self && $0.title == keys }), register(UInt32(code), UInt32(modifiers)) else { restore(); return false }
        prefs.set(code, forKey: name + "KeyCode")
        prefs.set(modifiers, forKey: name + "KeyModifiers")
        prefs.set(keys, forKey: name + "KeyTitle")
        if id == Self.forwardID && !WindowSwitcher.enabled { unregister() }
        return true
    }
    func clear() {
        unregister()
        ["KeyCode", "KeyModifiers", "KeyTitle"].forEach { prefs.removeObject(forKey: name + $0) }
    }
    func unregister() {
        if let reference {
            UnregisterEventHotKey(reference)
            Self.registrationCount -= 1
        }
        reference = nil
        if let reverse { UnregisterEventHotKey(reverse) }
        reverse = nil
        Self.releaseUnusedHandler()
    }
    private func register(_ code: UInt32, _ modifiers: UInt32) -> Bool {
        unregister()
        if Self.handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            guard InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var pressed = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                guard pressed.signature == 0x4D6E6978 else { return OSStatus(eventNotHandledErr) }
                if pressed.id == HotKey.reverseID { WindowSwitcher.advance(reverse: true) }
                else { HotKey.all.first { $0.id == pressed.id }?.run() }
                return noErr
            }, 1, &type, nil, &Self.handler) == noErr else { return false }
        }
        guard RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: 0x4D6E6978, id: id),
                                  GetApplicationEventTarget(), 0, &reference) == noErr else {
            reference = nil
            Self.releaseUnusedHandler()
            return false
        }
        Self.registrationCount += 1
        if id == Self.forwardID && WindowSwitcher.enabled && modifiers & UInt32(shiftKey) == 0 {
            // A system shortcut may already own the reverse chord. Arrow keys still work.
            RegisterEventHotKey(code, modifiers | UInt32(shiftKey), EventHotKeyID(signature: 0x4D6E6978, id: Self.reverseID),
                                GetApplicationEventTarget(), 0, &reverse)
        }
        return true
    }
    private static func name(_ event: NSEvent) -> String {
        let special: [Int: String] = [kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                      kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        return special[Int(event.keyCode)] ?? (event.characters(byApplyingModifiers: []) ?? "").uppercased()
    }
}

/// Click, then press the new shortcut. Esc cancels and Delete removes the shortcut.
final class ShortcutButton: NSButton {
    var onFinish: (() -> Void)?
    private let key: HotKey
    private var monitor: Any?
    init(_ key: HotKey) {
        self.key = key
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(record)
        toolTip = "点击后按下快捷键。按 Esc 取消，按删除键清除。"
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    func update() { title = key.title ?? "设置快捷键" }
    @objc private func record() {
        guard monitor == nil else { stop(); return }
        title = "按下快捷键…"
        key.unregister()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            guard event.type == .keyDown else { stop(); return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option])
            if event.keyCode == UInt16(kVK_Escape) { stop() }
            else if flags.isEmpty && [kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode)) { key.clear(); stop() }
            else if flags.isEmpty { title = "需包含 ⌘、⌃ 或 ⌥" }
            else if key.set(event) { stop(restore: false) }
            else { title = "已被占用，请换一个" }
            return nil
        }
    }
    private func stop(restore: Bool = true) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if restore { key.restore() }
        update()
        onFinish?()
    }
    override func viewWillMove(toWindow window: NSWindow?) { if window == nil && monitor != nil { stop() } }
}
