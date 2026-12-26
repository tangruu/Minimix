import Cocoa
import IOKit.hid
import ServiceManagement
import UserNotifications

/// Drag-installing an app doesn't run code. Offer setup on the first interactive
/// launch from an Applications folder, never in the build folder or on the disk image.
final class PermissionGuide: NSView {
    static let completedKey = "PermissionGuideCompleted"

    static func presentIfNeeded(on parent: NSWindow, bundle: URL = Bundle.main.bundleURL) {
        guard !prefs.bool(forKey: completedKey), parent.attachedSheet == nil else { return }
        let roots = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        guard roots.contains(where: { bundle.standardizedFileURL.path.hasPrefix($0.standardizedFileURL.path + "/") }) else { return }

        let alert = NSAlert()
        alert.messageText = "设置 Minimix"
        alert.informativeText = "以下功能按需开启。未授权不影响其他功能，以后也可以在使用时设置。"
        alert.accessoryView = PermissionGuide()
        alert.addButton(withTitle: "继续使用")
        alert.addButton(withTitle: "跳过")
        alert.beginSheetModal(for: parent) { _ in
            prefs.set(true, forKey: completedKey)
        }
    }

    private let notifications = NSButton(), login = NSButton(), accessibility = NSButton(), input = NSButton()
    private let note = NSTextField(wrappingLabelWithString: "")
    private var requesting = false
    private var generation = 0

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 244))
        let rows: [(String, String, NSButton, Selector)] = [
            ("横幅通知", "性能指标超过阈值时提醒", notifications, #selector(allowNotifications)),
            ("登录时启动", "登录 Mac 后在后台启动", login, #selector(allowLogin)),
            ("辅助功能", "清洁键盘时拦截更多系统快捷键", accessibility, #selector(allowAccessibility)),
            ("输入监控", "部分罗技鼠标读取电量和 DPI 时需要", input, #selector(allowInput))
        ]
        for (index, row) in rows.enumerated() {
            let (title, help, button, action) = row
            let y = 198 - CGFloat(index) * 50
            let name = NSTextField(labelWithString: title)
            name.font = .systemFont(ofSize: 13, weight: .medium)
            name.frame = NSRect(x: 0, y: y + 22, width: 260, height: 19)
            let detail = NSTextField(labelWithString: help)
            detail.font = .systemFont(ofSize: 12)
            detail.textColor = .secondaryLabelColor
            detail.frame = NSRect(x: 0, y: y + 3, width: 265, height: 18)
            button.frame = NSRect(x: 276, y: y + 7, width: 124, height: 30)
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.setAccessibilityHelp(help)
            button.identifier = .init(title)
            addSubview(name)
            addSubview(detail)
            addSubview(button)
        }
        note.frame = NSRect(x: 0, y: 0, width: 400, height: 43)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        addSubview(note)
        notifications.title = "检查中…"
        notifications.isEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: NSApp)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    private func update(_ button: NSButton, _ title: String, enabled: Bool) {
        button.title = title
        button.isEnabled = enabled
        button.setAccessibilityLabel((button.identifier?.rawValue ?? "") + "，" + title)
    }

    @objc private func refresh() {
        let trusted = AXIsProcessTrusted()
        update(accessibility, trusted ? "已允许" : "授权…", enabled: !trusted)
        let listening = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        update(input, listening ? "已允许" : "授权…", enabled: !listening)
        switch SMAppService.mainApp.status {
        case .enabled: update(login, "已开启", enabled: false)
        case .requiresApproval: update(login, "前往批准…", enabled: true)
        case .notRegistered: update(login, "开启", enabled: true)
        default: update(login, "不可用", enabled: false)
        }
        guard !requesting else { return }
        generation += 1
        let current = generation
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let allowed = settings.authorizationStatus == .authorized && settings.alertSetting == .enabled
            let ready = allowed && settings.alertStyle == .banner
            let title = ready ? "已允许" : settings.authorizationStatus == .notDetermined ? "允许…" : "通知设置…"
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == current, !requesting else { return }
                update(notifications, title, enabled: !ready)
            }
        }
    }

    @objc private func allowNotifications() {
        let center = UNUserNotificationCenter.current()
        requesting = true
        notifications.isEnabled = false
        center.getNotificationSettings { [weak self] settings in
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert]) { granted, error in
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        requesting = false
                        note.stringValue = error?.localizedDescription ?? (granted ? "" : "可稍后在“系统设置 → 通知 → Minimix”中允许横幅。")
                        refresh()
                    }
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    requesting = false
                    refresh()
                    note.stringValue = "在“通知”中选择 Minimix，允许通知并选择横幅样式。"
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
        }
    }

    @objc private func allowLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .notRegistered { try service.register() }
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { note.stringValue = error.localizedDescription }
        refresh()
    }
    @objc private func allowAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func allowInput() {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }
}
