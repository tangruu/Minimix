import Cocoa

final class WindowSwitcherSettings: NSView {
    private let toggle = NSSwitch()
    private let thumbnails = NSSwitch()
    private let size = NSSegmentedControl()
    private let delay = NSPopUpButton()
    private let example = NSView(frame: NSRect(x: 337, y: 123, width: 306, height: 208))
    private let shortcut = ShortcutButton(.windows)
    private let status = NSTextField(labelWithString: "")
    private let modeMark = NSTextField(labelWithString: "•")
    private let appMode = NSTextField(labelWithString: "应用模式：按应用切换")
    private let windowMode = NSTextField(labelWithString: "窗口模式：可选择同一应用的不同窗口（需允许辅助功能）")
    private let previewStatus = NSTextField(wrappingLabelWithString: "")
    private var appsOnly = true
    private let defaultKey = NSButton(title: "恢复默认", target: nil, action: nil)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 680, height: 604))
        label("多窗口切换", 26, 553, 20, .semibold)
        group(535, 151)
        label("启用多窗口切换", 46, 501, 14, .medium)
        for (index, field) in [appMode, windowMode].enumerated() {
            field.frame = NSRect(x: 78, y: 477 - 22 * index, width: 555, height: 17)
            field.autoresizingMask = [.width, .minYMargin]
            addSubview(field)
        }
        modeMark.font = .systemFont(ofSize: 12, weight: .medium)
        modeMark.textColor = .controlAccentColor
        modeMark.sizeToFit()
        modeMark.autoresizingMask = [.minYMargin]
        modeMark.setAccessibilityElement(false)
        addSubview(modeMark)
        toggle.target = self
        toggle.action = #selector(change)
        toggle.setAccessibilityLabel("启用多窗口切换")
        place(toggle, 592, 497, 42, 26)
        label("切换快捷键", 46, 414, 13)
        defaultKey.target = self
        defaultKey.action = #selector(reset)
        place(defaultKey, 377, 410, 96, 28)
        shortcut.setAccessibilityLabel("切换快捷键")
        shortcut.onFinish = { [weak self] in
            if HotKey.windows.title == nil { WindowSwitcher.enabled = false; WindowSwitcher.dismiss() }
            self?.sync()
        }
        place(shortcut, 478, 410, 160, 28)
        status.font = .systemFont(ofSize: 12)
        status.frame = NSRect(x: 60, y: 386, width: 574, height: 20)
        status.autoresizingMask = [.width, .minYMargin]
        status.lineBreakMode = .byTruncatingTail
        addSubview(status)

        let permissions = NSButton(title: "权限管理…", target: self, action: #selector(managePermissions))
        place(permissions, 507, 550, 145, 30)
        label("窗口缩略图", 26, 350, 14, .semibold)
        group(340, 226)
        label("显示静态缩略图", 46, 301, 13, .medium)
        thumbnails.target = self
        thumbnails.action = #selector(changePreviews)
        thumbnails.setAccessibilityLabel("显示静态缩略图")
        place(thumbnails, 198, 297, 42, 26)
        thumbnails.autoresizingMask = [.minYMargin]
        previewStatus.frame = NSRect(x: 46, y: 277, width: 198, height: 20)
        previewStatus.font = .systemFont(ofSize: 12)
        previewStatus.textColor = .secondaryLabelColor
        previewStatus.autoresizingMask = [.minYMargin]
        addSubview(previewStatus)
        label("静态预览加载延迟", 46, 248, 13, .medium)
        delay.addItems(withTitles: SwitcherPreview.delays.map { $0 == 0 ? "立即加载" : "\($0) 毫秒" })
        delay.target = self
        delay.action = #selector(changeDelay)
        delay.setAccessibilityLabel("静态预览加载延迟")
        place(delay, 42, 216, 200, 28)
        delay.autoresizingMask = [.minYMargin]
        label("缩略图大小", 46, 174, 13, .medium)
        size.segmentCount = SwitcherPreview.Size.allCases.count
        for option in SwitcherPreview.Size.allCases {
            size.setLabel(option.title, forSegment: option.rawValue)
        }
        size.trackingMode = .selectOne
        size.target = self
        size.action = #selector(resizeSample)
        size.setAccessibilityLabel("缩略图大小")
        place(size, 44, 142, 196, 28)
        size.autoresizingMask = [.minYMargin]
        example.autoresizingMask = [.minXMargin, .minYMargin]
        addSubview(example)
        sync()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func group(_ top: CGFloat, _ height: CGFloat) {
        let box = NSBox(frame: NSRect(x: 26, y: top - height, width: 628, height: height))
        box.boxType = .custom
        box.cornerRadius = 14
        box.fillColor = AppStyle.surface
        box.borderColor = .separatorColor
        box.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        box.autoresizingMask = [.width, .minYMargin]
        addSubview(box)
    }

    private func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                       _ weight: NSFont.Weight = .regular, _ secondary: Bool = false) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: x, y: y))
        label.autoresizingMask = [.minYMargin]
        addSubview(label)
    }

    private func place(_ control: NSControl, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        control.frame = NSRect(x: x, y: y, width: width, height: height)
        control.autoresizingMask = [.minXMargin, .minYMargin]
        addSubview(control)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(sync), name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(sync), name: NSApplication.didBecomeActiveNotification, object: NSApp)
            sync()
        }
    }

    @objc private func sync() {
        let enabled = WindowSwitcher.enabled
        toggle.state = enabled ? .on : .off
        shortcut.update()
        if HotKey.windows.title == nil || HotKey.windows.title == "⌥⇥" { shortcut.title = "⌥ Tab" }
        defaultKey.isEnabled = HotKey.windows.title != nil && HotKey.windows.title != "⌥⇥"
        thumbnails.isEnabled = enabled
        let requested = prefs.bool(forKey: "SwitcherThumbnails")
        appsOnly = !PermissionGuide.accessibilityAllowed
        let current = appsOnly ? appMode : windowMode
        for field in [appMode, windowMode] {
            field.font = .systemFont(ofSize: 12, weight: field === current ? .medium : .regular)
            field.textColor = field === current ? .labelColor : .secondaryLabelColor
        }
        modeMark.setFrameOrigin(NSPoint(x: 64, y: current.frame.minY))
        toggle.setAccessibilityLabel(appsOnly ? "启用多窗口切换，当前为应用模式" : "启用多窗口切换，当前为窗口模式")
        let missing = requested && enabled ? missingPermissions(accessibility: !appsOnly) : nil
        let available = requested && enabled && missing == nil
        thumbnails.state = available ? .on : .off
        previewStatus.isHidden = missing == nil
        previewStatus.stringValue = missing.map { "缺少\($0)权限" } ?? ""
        thumbnails.setAccessibilityHelp(missing == nil ? "需要辅助功能和屏幕录制权限" : previewStatus.stringValue)
        size.selectedSegment = SwitcherPreview.size.rawValue
        updateSample()
        delay.selectItem(at: SwitcherPreview.delays.firstIndex(of: SwitcherPreview.delay) ?? 2)
        delay.isEnabled = available
        let conflict = enabled && !HotKey.windows.registered && !SessionActivity.shared.paused
        status.textColor = conflict ? .systemRed : .secondaryLabelColor
        if conflict { status.stringValue = "快捷键不可用，请换一个组合。" }
        else if enabled && !HotKey.windows.reverseRegistered { status.stringValue = "此组合不支持加按 ⇧ 后退，请用左方向键选择上一个窗口。" }
        else { status.stringValue = "" }
    }

    @objc private func change() {
        let key = HotKey.windows
        WindowSwitcher.enabled = toggle.state == .on
        if WindowSwitcher.enabled {
            if key.title == nil { _ = key.useOptionTab() } else { key.restore() }
        } else {
            key.unregister()
            WindowSwitcher.dismiss()
        }
        sync()
    }

    @objc private func reset() {
        if HotKey.windows.useOptionTab() { sync() }
        else { status.stringValue = "⌥ Tab 已被占用，已保留原快捷键。" }
    }

    @objc private func managePermissions() {
        if let window { PermissionGuide.present(on: window) }
    }

    private func missingPermissions(accessibility: Bool) -> String? {
        switch (accessibility, PermissionGuide.captureAllowed) {
        case (false, false): return "辅助功能和屏幕录制"
        case (false, true): return "辅助功能"
        case (true, false): return "屏幕录制"
        case (true, true): return nil
        }
    }

    @objc private func changePreviews() {
        let enable = thumbnails.state == .on
        if enable, let missing = missingPermissions(accessibility: PermissionGuide.accessibilityAllowed) {
            thumbnails.state = .off
            guard let window else { return }
            PermissionGuide.present(on: window, message: "显示静态缩略图还需要\(missing)权限。授权后点击“完成”重新检查。更改屏幕录制权限后可能需要重启 Minimix。") { [weak self] in
                guard let self else { return }
                if missingPermissions(accessibility: PermissionGuide.accessibilityAllowed) == nil,
                   !prefs.bool(forKey: "SwitcherThumbnails") {
                    prefs.set(true, forKey: "SwitcherThumbnails")
                }
                sync()
            }
            return
        }
        prefs.set(enable, forKey: "SwitcherThumbnails")
        sync()
    }

    @objc private func resizeSample() {
        guard let option = SwitcherPreview.Size(rawValue: size.selectedSegment) else { return }
        SwitcherPreview.size = option
        updateSample()
    }

    private func updateSample() {
        example.subviews.forEach { $0.removeFromSuperview() }
        let sample = SwitcherPreview.sample(appsOnly: appsOnly, showThumbnail: thumbnails.state == .on)
        sample.setFrameOrigin(NSPoint(x: floor((example.bounds.width - sample.frame.width) / 2),
                                      y: floor((example.bounds.height - sample.frame.height) / 2)))
        example.addSubview(sample)
    }

    @objc private func changeDelay() {
        let index = delay.indexOfSelectedItem
        guard SwitcherPreview.delays.indices.contains(index) else { return }
        SwitcherPreview.delay = SwitcherPreview.delays[index]
    }
}
