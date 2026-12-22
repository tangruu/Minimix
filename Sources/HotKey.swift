import Cocoa
import Carbon

/// Global shortcuts for the panel and for a few quick actions. The system delivers them, so Minimix never watches the keyboard.
final class HotKey {
    static let panel = HotKey(1, "Panel") { PanelController.shared.toggle() }
    static let actions: [QuickAction: HotKey] = Dictionary(uniqueKeysWithValues: QuickAction.allCases.filter(\.canHaveHotKey).enumerated().map { index, action in
        (action, HotKey(UInt32(index) + 2, "Action." + action.rawValue) { if action.problem == nil { action.run() } })
    })
    static var all: [HotKey] { [panel] + actions.values }
    private static var handler: EventHandlerRef?

    private let id: UInt32, name: String, run: () -> Void
    private var reference: EventHotKeyRef?
    var title: String? { prefs.string(forKey: name + "KeyTitle") }
    private init(_ id: UInt32, _ name: String, run: @escaping () -> Void) { (self.id, self.name, self.run) = (id, name, run) }

    func restore() {
        guard title != nil else { return }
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
        guard !Self.all.contains(where: { $0 !== self && $0.title == keys }), register(UInt32(event.keyCode), UInt32(modifiers)) else { restore(); return false }
        prefs.set(Int(event.keyCode), forKey: name + "KeyCode")
        prefs.set(modifiers, forKey: name + "KeyModifiers")
        prefs.set(keys, forKey: name + "KeyTitle")
        return true
    }
    func clear() {
        unregister()
        ["KeyCode", "KeyModifiers", "KeyTitle"].forEach { prefs.removeObject(forKey: name + $0) }
    }
    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }
    private func register(_ code: UInt32, _ modifiers: UInt32) -> Bool {
        unregister()
        if Self.handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var pressed = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                HotKey.all.first { $0.id == pressed.id }?.run()
                return noErr
            }, 1, &type, nil, &Self.handler)
        }
        return RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: 0x4D6E6978, id: id), GetApplicationEventTarget(), 0, &reference) == noErr
    }
    private static func name(_ event: NSEvent) -> String {
        let special: [Int: String] = [kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                      kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        return special[Int(event.keyCode)] ?? (event.characters(byApplyingModifiers: []) ?? "").uppercased()
    }
}

/// Click, then press the new shortcut. Esc cancels and Delete removes the shortcut.
final class ShortcutButton: NSButton {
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
    private func update() { title = key.title ?? "设置快捷键" }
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
    }
    override func viewWillMove(toWindow window: NSWindow?) { if window == nil && monitor != nil { stop() } }
}
