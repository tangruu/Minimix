import Cocoa

/// Exercise the actual AppKit controls in a new preferences domain on each run.
@MainActor enum Regression {
    nonisolated static func start() {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("local.minimix.tests.") == true)
        Task { @MainActor in
            await wait(0.6)
            await permissions()
            do { try sogou() } catch { print(error); exit(1) }
            await mouseTest()
            dataTest()
            shortcuts()
            alerts()
            fanCard()
            batteryCard()
            await clock()
            await copyAddress()
            await pages()
            let notch = NotchStrip.shared
            let original = notch.find
            for _ in 0..<10 {
                notch.find = { nil }
                notch.set(true)
                check(!notch.isOn && notch.requested && notch.strip == nil)
                notch.find = original
                notch.watch()
                if let strip = notch.strip {
                    check(notch.isOn)
                    strip.orderOut(nil)
                    check(!notch.isOn)
                    notch.watch()
                    check(notch.isOn)
                }
                notch.set(false)
                check(!notch.isOn && !notch.requested && notch.strip == nil)
            }
            print("PASS notch state and lifecycle, screen available", notch.available, "dark text", notch.hasDarkText)
            await cycles()
            print("PASS: menu bar, settings, panels and window lifecycle")
            NSApp.terminate(nil)
        }
    }

    private static func wait(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    private static func check(_ passed: Bool, line: Int = #line) {
        if !passed {
            print("FAIL: Regression.swift line \(line)")
            exit(1)
        }
    }

    private static func permissions() async {
        let parent = appDelegate.controller!.window!
        let installed = URL(fileURLWithPath: "/Applications/Minimix.app")
        check(parent.attachedSheet == nil)
        PermissionGuide.presentIfNeeded(on: parent, bundle: URL(fileURLWithPath: "/Volumes/Minimix/Minimix.app"))
        check(parent.attachedSheet == nil && !prefs.bool(forKey: PermissionGuide.completedKey))
        PermissionGuide.presentIfNeeded(on: parent, bundle: installed)
        await wait(0.55)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        guard let sheet = parent.attachedSheet, let content = sheet.contentView else { check(false); return }
        let views = descendants(content)
        let guide = views.compactMap { $0 as? PermissionGuide }.first!
        let buttons = guide.subviews.compactMap { $0 as? NSButton }
        check(buttons.count == 6 && buttons.allSatisfy { guide.bounds.contains($0.frame) })
        check(buttons.first?.title != "检查中…")
        PermissionGuide.presentIfNeeded(on: parent, bundle: installed)
        check(parent.attachedSheet === sheet)
        views.compactMap { $0 as? NSButton }.first { $0.title == "跳过" }?.performClick(nil)
        await wait(0.6)
        check(parent.attachedSheet == nil && prefs.bool(forKey: PermissionGuide.completedKey))
        PermissionGuide.presentIfNeeded(on: parent, bundle: installed)
        check(parent.attachedSheet == nil)
        print("PASS first launch, DMG exclusion, permission status, skip, no duplicate sheet")
    }

    private static func sogou() throws {
        let url = URL(fileURLWithPath:"build/"+UUID().uuidString)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        let sg=SogouRules(directory:url,defaults:prefs)
        let rows=[["identifier":"test.old","isCheck":"0","number":"1"],["identifier":"test.untouched","isCheck":"1","number":"2"]]
        let encoder=PropertyListEncoder()
        try encoder.encode(rows).write(to:sg.file)
        try encoder.encode(["keyAutoEngMode":"1"]).write(to:url.appendingPathComponent("UserPreferences.plist"))
        func load() -> [[String:String]] {try! PropertyListDecoder().decode([[String:String]].self,from:Data(contentsOf:sg.file))}
        let request=["test.old":["english":"1"],"test.new":["english":"1"],"test.no":["english":"0"]]
        try sg.sync(request)
        check(load().count == 3 && load()[0]["isCheck"]=="1")
        try sg.sync([:])
        check(load()==rows)
        try sg.sync(request)
        var modified=load()
        modified[2]["isCheck"]="0"
        try encoder.encode(modified).write(to:sg.file)
        try sg.sync([:])
        check(load()[2]["isCheck"]=="0" && load()[1]==rows[1])
        print("PASS Sogou plist restore and outside changes")
    }
    private struct MouseStub:MouseModule {
        let value:MouseReport
        func read(fresh:Bool) -> MouseReport { value }
    }
    private static func mouseTest() async {
        let reader=MouseReader()
        let mouse=Mouse(key:"test",name:"Test mouse",connection:"USB",battery:34,dpi:1200)
        for report in [MouseReport(mice:[mouse]),MouseReport(silent:["test"]),MouseReport(silent:["other"],needsPermission:true)] {
            reader.modules=[MouseStub(value:report)]
            await withCheckedContinuation { c in reader.read { c.resume() } }
            if report.needsPermission {check(reader.hasUnknownSilent && reader.mice.isEmpty && reader.needsPermission)}
            else {check(reader.mice.count == 1 && reader.mice[0].batteryText=="34%" && reader.mice[0].answered == report.silent.isEmpty)}
        }
        let ranges=LogitechMice.ranges([1,144,224,50,12,128,0])
        check(ranges.count==1 && ranges[0].low==400 && ranges[0].high==3200 && ranges[0].step==50)
        check(LogitechMice.ranges([0xE0,12]).isEmpty)
        print("PASS mouse sleep, disconnect, permission, DPI")
    }
    private static func dataTest() {
        let data:Properties=["ExternalConnected":true,"IsCharging":true,"InstantAmperage":500,"Voltage":12000,"CurrentCapacity":50.0,"MaxCapacity":100.0,"PowerTelemetryData":["SystemVoltageIn":20000,"SystemCurrentIn":1500,"AdapterEfficiencyLoss":900]]
        let reading=PowerReading(data)
        check(reading.charge==6 && reading.level=="50%" && reading.input==30 && reading.wall==30.9)
        var disconnected=data
        disconnected["ExternalConnected"]=false
        disconnected["IsCharging"]=false
        disconnected["InstantAmperage"] = -200
        let off=PowerReading(disconnected)
        check(off.input==nil && off.charge == -2.4 && off.status=="电池供电")
        check(!PowerReading([:]).available && ChargerDetails(disconnected)==nil)
        let home=NSRect(x:0,y:0,width:100,height:100), other=NSRect(x:100,y:0,width:100,height:100)
        check(DockLock.edges(home:home,screens:[home,other]) == [NSRect(x:100,y:0,width:100,height:3)])
        check(DockLock.edges(home:home,screens:[home,home.offsetBy(dx:0,dy:100)]).isEmpty)
        prefs.set(["saver","unknown","awake"],forKey:"PanelActionOrder")
        check(QuickAction.ordered.count==QuickAction.allCases.count && QuickAction.ordered.first == .saver)
        QuickAction.setOrder(nil)
        print("PASS power, dock edges, legacy actions")
    }

    private static func shortcuts() {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.command, .control, .option, .shift], timestamp: 0, windowNumber: 0,
            context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40)!
        check(WindowSwitcher.wrapped(-1, count: 4) == 3)
        check(WindowSwitcher.wrapped(5, count: 4) == 1)
        check(WindowSwitcher.wrapped(0, count: 0) == 0)
        check(!WindowSwitcher.enabled && !HotKey.windows.registered)
        let panel = HotKey.panel, awake = HotKey.actions[.awake]!
        check(panel.set(event) && panel.title != nil)
        check(!awake.set(event) && awake.title == nil)
        panel.unregister()
        panel.restore()
        panel.clear()
        check(panel.title == nil && awake.set(event))
        awake.clear()
        check(HotKey.windows.set(event) && !HotKey.windows.registered)
        WindowSwitcher.enabled = true
        HotKey.windows.restore()
        check(HotKey.windows.registered && !panel.set(event))
        SessionActivity.shared.handle(SessionActivity.locked)
        check(!HotKey.windows.registered)
        SessionActivity.shared.handle(SessionActivity.unlocked)
        check(HotKey.windows.registered)
        WindowSwitcher.enabled = false
        HotKey.windows.clear()
        check(!HotKey.windows.registered && !HotKey.windows.reverseRegistered)
        for _ in 0..<10 {
            KeepAwake.shared.set(true)
            check(KeepAwake.shared.isOn)
            KeepAwake.shared.set(false)
            check(!KeepAwake.shared.isOn)
        }
        print("PASS shortcut registration, conflicts, restore, removal and ten display assertion cycles")
    }

    private static func alerts() {
        var grant = false
        let view = MonitorSettingsView { $0(grant) }
        check(view.alertChecks.allSatisfy(\.isEnabled) && view.thresholds.allSatisfy(\.isEnabled))
        toggle(view.monitoring, true)
        toggle(view.readoutChecks[0], true)
        view.setFrameSize(NSSize(width: 590, height: 640))
        for (box, field) in zip(view.alertChecks, view.thresholds) {
            check(box.frame.maxX < field.frame.minX)
            check(view.bounds.contains(view.convert(field.bounds, from: field)))
            check(box.accessibilityLabel() != nil && field.accessibilityLabel() != nil)
        }
        let metric = AlertMetric.temperature
        let input = view.thresholds[0]
        check(input.isEnabled && input.integerValue == 40 && !metric.enabled)
        toggle(view.alertChecks[0], true)
        check(!metric.enabled && view.alertChecks[0].state == .off)
        grant = true
        toggle(view.alertChecks[0], true)
        check(metric.enabled)
        func edit(_ text: String) {
            input.stringValue = text
            check(input.sendAction(input.action, to: input.target))
        }
        edit("bad")
        edit("121")
        check(metric.threshold == 40 && input.integerValue == 40)
        var snapshot = SystemSnapshot()
        var events = [AlertMetric]()
        func sample(_ degrees: Double?) {
            snapshot.cpuTemperature = degrees
            MonitorAlerts.shared.check(snapshot) { type, _ in events.append(type) }
        }
        sample(40)
        check(events.isEmpty)
        sample(40.1)
        sample(nil)
        sample(48)
        check(events == [.temperature])
        sample(39)
        sample(42)
        check(events.count == 2)
        edit("45")
        sample(43)
        check(events.count == 2 && metric.threshold == 45)
        sample(46)
        check(events.count == 3)
        prefs.set(1, forKey: Temperature.key)
        check(metric.threshold == 113 && metric.unit == "°F")
        metric.threshold = 104
        prefs.set(0, forKey: Temperature.key)
        check(metric.threshold == 40)
        toggle(view.readoutChecks[0], false)
        sample(35)
        sample(55)
        check(events.count == 4 && events.last == .temperature)
        toggle(view.alertChecks[0], false)
        check(!metric.enabled)
        snapshot.cpu = .init(user: 0.5, system: 0.25)
        snapshot.gpu = .init(device: 0.5, renderer: 0, tiler: 0)
        snapshot.memoryUsed = snapshot.memoryTotal / 2
        snapshot.power = 12
        check(AlertMetric.cpu.value(snapshot) == 75 && AlertMetric.gpu.value(snapshot) == 50)
        check(AlertMetric.memory.value(snapshot) == 50 && AlertMetric.power.value(snapshot) == 12)
        toggle(view.alertChecks[1], true)
        toggle(view.readoutChecks[2], true)
        toggle(view.alertChecks[2], true)
        snapshot.cpu = .init(user: 0.8, system: 0.1)
        snapshot.gpu = .init(device: 0.91, renderer: 0, tiler: 0)
        sample(nil)
        check(events.count == 5 && events.last == .gpu)
        snapshot.cpu = .init(user: 0.91, system: 0)
        sample(nil)
        check(events.count == 6 && events.last == .cpu)
        toggle(view.alertChecks[1], false)
        toggle(view.alertChecks[2], false)
        toggle(view.readoutChecks[2], false)
        toggle(view.readoutChecks[1], false)
        let bar = BarReadout.shared
        check(!BarReadout.enabled && !Setting.barMemory.enabled)
        toggle(view.alertChecks[3], true)
        check(bar.running && bar.sampledParts == [.memory] && view.interval.isEnabled)
        check(bar.items[.barMemory]?.isVisible != true)
        snapshot.memoryUsed = snapshot.memoryTotal * 0.95
        sample(nil)
        check(events.last == .memory)
        toggle(view.monitoring, true)
        check(!Setting.barMemory.enabled && bar.sampledParts.contains(.memory))
        toggle(view.monitoring, false)
        check(bar.sampledParts == [.memory])
        SessionActivity.shared.handle(SessionActivity.locked)
        check(!bar.running && bar.sampledParts.isEmpty)
        SessionActivity.shared.handle(SessionActivity.unlocked)
        check(bar.running && bar.sampledParts == [.memory])
        toggle(view.alertChecks[3], false)
        check(!bar.running && !view.interval.isEnabled)
        Setting.barCPU.set(false)
        prefs.removeObject(forKey: "MenuBarMonitoring")
        BarReadout.shared.update()
        print("PASS thresholds, permission denial, units, repeated samples, recovery and disabled alerts")
    }

    private static func copyAddress() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let button = NetworkAddressButton(frame: NSRect(x: 0, y: 0, width: 161.5, height: 26), clipboard: board)
        check(!button.isEnabled)
        button.update("192.0.2.1")
        button.performClick(nil)
        check(board.string(forType: .string) == "192.0.2.1")
        button.update("192.0.2.1")
        check(button.title == "IP 已复制到剪贴板")
        await wait(1.8)
        check(button.title == "192.0.2.1")
        button.update(nil)
        check(!button.isEnabled && button.title == "未连接")
        print("PASS IP copy and feedback on isolated pasteboard")
    }

    private static func fanCard() {
        check(!Setting.fan.enabled && !Setting.barFan.enabled)
        func rpm(_ value: Float) -> Int? {
            withUnsafeBytes(of: value) { SMC.rpm(Array($0)[...], format: "flt ") }
        }
        check(rpm(2350.4) == 2350 && rpm(0) == 0 && rpm(-1) == nil && rpm(.nan) == nil)
        check(SMC.rpm([0x1f, 0x40][...], format: "fpe2") == 2000)
        check(SMC.rpm([0x1f][...], format: "fpe2") == nil)
        let card = StatCard.fan()
        card.showFan(2234)
        check(card.accessibilityLabel()?.contains("2234 RPM") == true)
        card.showFan(0)
        check(card.accessibilityLabel()?.contains("0 RPM") == true)
        card.showFan(nil)
        check(card.accessibilityLabel()?.contains("RPM") == false)
        print("PASS first fan decoding, zero and unavailable. Fanless Air", SystemStats.fanlessAir)
    }

    private static func batteryCard() {
        var cache = BatteryEstimate()
        let start = ContinuousClock.now
        var queries = 0
        func estimate(_ plugged: Bool?, _ seconds: Int) -> String? {
            cache.text(plugged: plugged, at: start.advanced(by: .seconds(seconds))) {
                queries += 1
                return 7200
            }
        }
        check(estimate(nil, 0) == nil && estimate(true, 1) == nil && queries == 0)
        check(estimate(false, 2) == "约 2 小时")
        for second in 2...61 { check(estimate(false, second) == "约 2 小时") }
        check(queries == 1 && estimate(false, 62) == "约 2 小时" && queries == 2)
        check(estimate(true, 63) == nil && estimate(false, 64) == "估算中" && queries == 2)
        check(estimate(true, 150) == nil && queries == 2)
        check(estimate(false, 151) == "约 2 小时" && queries == 3)
        var data: Properties = ["ExternalConnected": true, "InstantAmperage": 0, "Voltage": 12000, "Temperature": 3250, "CurrentCapacity": 73.0, "MaxCapacity": 100.0]
        let report = #"{"SPPowerDataType":[{"_name":"spbattery_information","sppower_battery_health_info":{"sppower_battery_cycle_count":46,"sppower_battery_health_maximum_capacity":"89%"}}]}"#
        let snapshot = BatteryHealth.parse(Data(report.utf8))!
        check(snapshot.maximumCapacity == 89 && snapshot.cycles == 46)
        let partial = BatteryHealth.parse(Data(report.replacingOccurrences(of: "89%", with: "101%").utf8))
        check(partial?.maximumCapacity == nil && partial?.cycles == 46)
        check(BatteryHealth.parse(Data("{}".utf8)) == nil)
        var health = BatteryHealth(cycles: nil, maximumCapacity: 89)
        func rows(_ duration: String? = nil) -> [String] {
            let cells = PanelController.batteryItems(PowerReading(data), duration: duration, health: health)
            check(cells.count == 6 && cells[4].y == 70 && cells[2].y == 53 && cells[1].color == .labelColor && cells[1].y == 36 && cells[1].size == 12)
            return cells.map(\.text)
        }
        check(rows() == ["电量", "73%", "电池状态", "未充电", "循环 —", "健康 89%"])
        health = BatteryHealth(cycles: 0, maximumCapacity: 89)
        check(rows()[4] == "循环 0 次")
        health = snapshot
        data["CycleCount"] = 47 // Later live readings must not replace the startup count.
        check(rows()[4] == "循环 46 次")
        data["FullyCharged"] = true
        check(rows()[3] == "已充满")
        data["IsCharging"] = true
        data["InstantAmperage"] = 1000
        check(rows().prefix(4) == ["电量", "73%", "电池状态", "充电中"])
        data["ExternalConnected"] = false
        data["IsCharging"] = false
        data["InstantAmperage"] = -500
        check(rows("约 2 小时") == ["电量", "73%", "预计续航", "约 2 小时", "循环 46 次", "健康 89%"])
        data.removeValue(forKey: "ExternalConnected")
        check(rows()[3] == "未知")
        print("PASS battery rows and 60-second estimate limit across power changes")
    }

    private static func clock() async {
        check(!Setting.clock.enabled && clockTimer == nil && !BarReadout.shared.running)
        check(item.isVisible && item.button?.image?.isTemplate == true && item.button?.title == "")
        let panel = PanelController.shared
        Setting.fan.set(true)
        panel.toggle(item.button)
        check(panel.isOpen && !panel.showsClock && panel.watchingBattery)
        func cards(_ view: NSView) -> [StatCard] {
            view.subviews.compactMap { $0 as? StatCard } + view.subviews.flatMap(cards)
        }
        let battery = cards(panel.window!.contentView!).first { $0.accessibilityLabel()?.hasPrefix("电池 ") == true }
        check(battery?.accessibilityLabel()?.contains("，电量，") == true)
        let content = battery!.superview!
        let fan = cards(content).first { $0.accessibilityLabel()?.hasPrefix("风扇 ") == true }
        check(fan?.frame.size == battery?.frame.size)
        if SystemStats.fanlessAir { check(fan?.accessibilityLabel()?.contains("无风扇") == true) }
        Setting.fan.set(false)
        let network = cards(content).first { $0.accessibilityLabel()?.hasPrefix("网络") == true }
        let ip = content.subviews.compactMap { $0 as? NetworkAddressButton }.first!
        check(network?.frame.contains(ip.frame) == true)
        let point = content.convert(NSPoint(x: ip.frame.midX, y: ip.frame.midY), to: content.superview)
        check(content.hitTest(point) === ip)
        let shortcuts = battery!.superview!.subviews.compactMap { $0 as? NSButton }.filter {
            QuickApps.paths.contains($0.identifier?.rawValue ?? "")
        }
        check(!shortcuts.isEmpty && shortcuts.allSatisfy { $0.frame.size == NSSize(width: 30, height: 30) })
        check(battery?.frame.size == NSSize(width: 177.5, height: 85))
        let ram = cards(content).first { $0.accessibilityLabel()?.hasPrefix("RAM ") == true }
        for _ in 0..<20 where ram?.accessibilityLabel()?.contains("%") != true { await wait(0.1) }
        check(ram?.accessibilityLabel()?.contains("%") == true)
        print("PASS live RAM percentage")
        check(PanelController.estimate(-2) == "估算中" && PanelController.estimate(-1) == "估算中")
        check(PanelController.estimate(59) == "不足 1 分钟" && PanelController.estimate(600) == "约 10 分钟")
        check(PanelController.estimate(7200) == "约 2 小时" && PanelController.estimate(19920) == "约 5 小时 32 分")
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let width = ("预计续航约 99 小时 59 分" as NSString).size(withAttributes: [.font:font]).width
        check(width + 24 + 4 <= 177.5)
        print("PASS battery estimate, width", width, "card", battery!.frame.size)
        SessionActivity.shared.handle(SessionActivity.locked)
        check(!panel.isOpen && !panel.watchingBattery)
        panel.open(monitor: true)
        check(!panel.isOpen)
        SessionActivity.shared.handle(SessionActivity.unlocked)
        check(!panel.isOpen)
        Setting.battery.set(false)
        panel.open(monitor: true)
        check(!panel.watchingBattery)
        panel.close()
        Setting.battery.set(true)
        Setting.clock.set(true)
        scheduleClock()
        await wait(0.35)
        check(ClockZone.main == .beijing && clockTimer?.timeInterval == 60)
        print("PASS: clock off by default, monitor icon and manual clock enable")
        prefs.set("system", forKey: "ClockSource")
        prefs.set(false, forKey: "display.dual")
        check(ClockZone.main == .system && ClockZone.second == nil)
        prefs.set(true, forKey: "display.dual")
        check(ClockZone.second == .beijing && !ClockZone.showsSecond)
        prefs.set("beijing", forKey: "ClockSource")
        check(ClockZone.main == .beijing)
        let center = NSWorkspace.shared.notificationCenter
        let bar = BarReadout.shared
        Setting.barMemory.set(true)
        bar.update()
        for _ in 0..<30 where !MenuBarActivity.clockVisible || !MenuBarActivity.readoutsVisible { await wait(0.1) }
        check(MenuBarActivity.clockVisible && MenuBarActivity.readoutsVisible)
        for _ in 0..<10 {
            center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            center.post(name: NSWorkspace.didWakeNotification, object: nil)
            NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
            check(clockTimer == nil && !bar.running)
            let ticks = bar.ticks
            center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
            center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            check(clockTimer == nil && !bar.running)
            center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
            check(clockTimer?.isValid == true && bar.running && bar.ticks == ticks + 1)
            let timer = clockTimer
            for window in [item.button?.window, bar.items[.barMemory]?.button?.window] {
                NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            check(clockTimer === timer && bar.ticks == ticks + 1)
        }
        let session = SessionActivity.shared
        let rules = inputManager.rules, enabled = inputManager.enabled
        inputManager.rules = ["local.minimix.unmatched": ["on": "1", "choice": Keyboard.remember]]
        prefs.set(true, forKey: "AutoInputEnabled")
        inputManager.configure()
        KeepAwake.shared.set(true)
        for _ in 0..<10 {
            let before = bar.ticks
            session.handle(SessionActivity.locked)
            session.handle(SessionActivity.locked)
            center.post(name: NSWorkspace.willSleepNotification, object: nil)
            center.post(name: NSWorkspace.didWakeNotification, object: nil)
            check(!inputManager.watching && clockTimer == nil && !bar.running && KeepAwake.shared.isOn)
            center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            session.handle(SessionActivity.unlocked)
            check(session.paused && !bar.running && bar.ticks == before)
            center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            session.handle(SessionActivity.unlocked)
            check(inputManager.watching && clockTimer != nil && bar.running && bar.ticks == before + 1)
            check(KeepAwake.shared.isOn)
        }
        KeepAwake.shared.set(false)
        prefs.set(enabled, forKey: "AutoInputEnabled")
        inputManager.rules = rules
        inputManager.configure()
        print("PASS 10 overlapping lock, sleep, wake and unlock cycles with keep awake")
        BarReadout.interval = 1
        bar.update()
        let start = bar.ticks
        await wait(2.5)
        check(bar.ticks == start + 2)
        print("PASS single 1-second timer and duplicate visibility events")
        BarReadout.interval = 3
        Setting.barMemory.set(false)
        bar.update()
        check(!bar.running)
    }

    private static func toggle(_ control: NSControl, _ on: Bool) {
        let state: NSControl.StateValue = on ? .on : .off
        if let button = control as? NSButton { button.state = state }
        if let button = control as? NSSwitch { button.state = state }
        check(control.sendAction(control.action, to: control.target))
    }

    private static func clockPage(_ view: ClockSettingsView) async {
        check(!view.clockPreview.isHidden)
        let card = view.secondZone.superview!
        check(view.clockPreview.frame.minY - card.frame.maxY == 16)
        toggle(view.clock, false)
        check(card.frame.maxY == view.clockPreview.frame.maxY)
        check(view.clockPreview.isHidden && clockTimer == nil && !view.secondZone.isEnabled)
        toggle(view.clock, true)
        await wait(0.35)
        for index in 0...ClockZone.choices.count {
            view.secondZone.selectItem(at: index)
            view.changeSecond()
            check(ClockZone.second == (index == 0 ? nil : ClockZone.choices[index - 1]))
            check(view.choice.isEnabled == (index != 0))
        }
        for index in [0, 1] {
            view.choice.selectItem(at: index)
            view.changeChoice()
            check(ClockZone.showsSecond == (index == 1))
        }
        for (button, option) in zip(view.formatChecks, ClockSettingsView.formats) {
            let original = option.0.enabled
            for on in [!original, original] {
                toggle(button, on)
                check(option.0.enabled == on && clockTimer?.timeInterval == (Setting.seconds.enabled ? 1 : 60))
            }
        }
        toggle(view.clock, false)
    }

    private static func monitorPage(_ view: MonitorSettingsView) async {
        check(!Setting.clock.enabled && view.monitoring.state == .off)
        let originalFrame = view.interval.superview!.frame
        toggle(view.monitoring, true)
        check(Setting.barCPU.enabled && !item.isVisible)
        let card = view.interval.superview!
        check(card.frame == originalFrame)
        func set(_ setting: Setting, _ on: Bool) {
            toggle(view.readoutChecks[BarReadout.readouts.firstIndex { $0.setting == setting }!], on)
        }
        if SystemStats.fanlessAir {
            set(.barFan, true)
            set(.barCPU, false)
            check(!BarReadout.shared.running && BarReadout.shared.value(.barFan) == "无风扇")
            check(view.automaticInterval.stringValue == "无需刷新")
            set(.barCPU, true)
            set(.barFan, false)
        }
        set(.barBattery, true)
        set(.barCPU, false)
        check(view.interval.isHidden && !view.automaticInterval.isHidden && view.automaticInterval.stringValue == "约 1 分钟")
        set(.barMouse, true)
        check(view.automaticInterval.stringValue == "自动")
        set(.barBattery, false)
        check(view.automaticInterval.stringValue == "约 5 分钟")
        set(.barCPU, true)
        set(.barMouse, false)
        check(!view.interval.isHidden && view.interval.isEnabled && view.automaticInterval.isHidden)
        print("PASS fixed monitor layout and automatic intervals")
        toggle(view.monitoring, false)
        check(Setting.barCPU.enabled && !BarReadout.shared.running)
        check(card.frame == originalFrame)
        check(item.isVisible && view.readoutChecks.allSatisfy { !$0.isEnabled })
        toggle(view.monitoring, true)
        for (button, readout) in zip(view.readoutChecks, BarReadout.readouts) {
            toggle(button, true)
            check(readout.setting.enabled && BarReadout.shared.items[readout.setting]?.button?.image?.isTemplate == true)
        }
        await wait(0.4)
        for _ in 0..<20 where !BarReadout.shared.running { await wait(0.1) }
        print("Monitor", view.interval.isEnabled, MenuBarActivity.readoutsVisible, BarReadout.shared.running,
              BarReadout.shared.items.values.map { $0.button?.window?.occlusionState.rawValue ?? 0 })
        check(view.interval.isEnabled && BarReadout.shared.running)
        toggle(view.monitoring, false)
        check(!Setting.clock.enabled && !BarReadout.shared.running)
        check(BarReadout.shared.items.values.allSatisfy { !$0.isVisible })
        toggle(view.monitoring, true)
        check(BarReadout.shared.items.values.allSatisfy { $0.isVisible })
        print("PASS independent switches and retained readouts")
        await wait(0.4)
        for _ in 0..<20 where !BarReadout.shared.running { await wait(0.1) }
        check(BarReadout.intervals.first == 1 && view.interval.itemTitles.first == "1 秒")
        for (index, seconds) in BarReadout.intervals.enumerated() {
            view.interval.selectItem(at: index)
            view.changeInterval()
            check(BarReadout.interval == seconds)
        }
        check(!item.isVisible && BarReadout.shared.running)
        for button in view.readoutChecks { toggle(button, false) }
        check(!BarReadout.shared.running && !view.interval.isEnabled && item.isVisible)
        check(view.monitoring.state == .off)
    }

    private static func general(_ view: GeneralView) {
        for value in [0, 100, 40] {
            view.opacity.integerValue = value
            view.changeOpacity()
            check(AppStyle.windowOpacity == value)
        }
        for pop in view.subviews.compactMap({ $0 as? NSPopUpButton }) {
            for index in Array(pop.itemArray.indices.reversed()) {
                pop.selectItem(at: index)
                check(pop.sendAction(pop.action, to: pop.target))
                switch pop.itemTitles.first {
                case "跟随系统":
                    check(NSApp.appearance?.name == ([nil, NSAppearance.Name.aqua, .darkAqua][index]))
                case "后台运行": check(prefs.integer(forKey: "CloseBehavior") == index)
                case "°C": check(Temperature.short(0) == (index == 0 ? "0°C" : "32°F"))
                case "GoldenGate": check(prefs.integer(forKey: "PanelAppearance") == index)
                default: check(false)
                }
            }
        }
    }

    private static func features(_ view: FeaturesView) {
        let actions = QuickAction.allCases
        // Ignore removed shortcuts in old preferences without losing the remaining choices.
        prefs.set(["awake", "lowPower", "dark"], forKey: "PanelActionOrder")
        prefs.set(["lowPower", "dark"], forKey: "PanelHiddenActions")
        check(QuickAction.ordered == [.awake, .dark] + actions.filter { $0 != .awake && $0 != .dark })
        check(QuickAction.ordered.filter(\.shown) == [.awake] + actions.filter { $0 != .awake && $0 != .dark })
        check(QuickAction(rawValue: "lowPower") == nil)
        QuickAction.setOrder(nil)
        prefs.removeObject(forKey: "PanelHiddenActions")
        check(view.table.numberOfRows == actions.count)
        for (row, action) in actions.enumerated() {
            let button = view.tableView(view.table, viewFor: view.table.tableColumns[0], row: row) as! NSButton
            toggle(button, false)
            check(!action.shown)
            toggle(button, true)
            check(action.shown)
        }
        let all = view.table.headerView!.subviews.compactMap { $0 as? NSButton }.first!
        all.performClick(nil)
        check(actions.allSatisfy { !$0.shown })
        all.performClick(nil)
        check(actions.allSatisfy { $0.shown })
        view.move(0, to: actions.count)
        check(QuickAction.ordered.last == actions.first)
        QuickAction.setOrder(nil)
        view.tabs.selectedSegment = 1
        view.changeTab()
        view.move(0, to: QuickApps.standard.count)
        check(QuickApps.paths.last == QuickApps.standard.first)
        let remove = view.tableView(view.table, viewFor: view.table.tableColumns[0], row: 0) as! NSButton
        remove.performClick(nil)
        check(QuickApps.paths.count == QuickApps.standard.count - 1)
        view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "恢复默认" }!.performClick(nil)
        check(QuickApps.paths == QuickApps.standard)
    }

    private static func input(_ controller: MainWindowController) async {
        let disabled = controller.editor!
        check(disabled.apps.isEmpty && !inputManager.watching)
        toggle(disabled.view.subviews.compactMap { $0 as? NSSwitch }.first!, true)
        let editor = controller.editor!
        for _ in 0..<100 where editor.apps.isEmpty { await wait(0.1) }
        check(!editor.apps.isEmpty && inputManager.enabled && !inputManager.watching)
        check(!editor.apps.contains { $0.id == Bundle.main.bundleIdentifier })
        let longName = String(repeating: "测试应用 Long Name ", count: 20)
        editor.visible = [InputApp(id: "local.minimix.tests.long", name: longName, url: Bundle.main.bundleURL)]
        editor.table.reloadData()
        editor.table.layoutSubtreeIfNeeded()
        let cell = editor.table.view(atColumn: 1, row: 0, makeIfNecessary: true) as! NSTableCellView
        let choice = editor.table.view(atColumn: 2, row: 0, makeIfNecessary: true) as! NSPopUpButton
        check(cell.textField?.stringValue == longName && cell.textField?.lineBreakMode == .byTruncatingTail)
        check(!cell.frame.intersects(choice.frame) && !choice.isEnabled)
        print("PASS long name and input selector bounds")
        let id = editor.apps[0].id
        editor.search.stringValue = id
        editor.filter()
        check(editor.visible.first?.id == id)
        let checkBox = editor.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! NSButton
        toggle(checkBox, true)
        check(inputManager.watching)
        toggle(editor.only, true)
        check(editor.visible.count == 1)
        let rule = editor.table.view(atColumn: 2, row: 0, makeIfNecessary: true) as! NSPopUpButton
        check(rule.isEnabled)
        rule.selectItem(at: 0)
        editor.choose(rule)
        check(!inputManager.watching)
        for index in [1, 0] {
            editor.fallback.selectItem(at: index)
            editor.chooseFallback(editor.fallback)
            check(inputManager.watching == (index == 1))
        }
        toggle(editor.view.subviews.compactMap { $0 as? NSSwitch }.first!, false)
        check(!inputManager.watching && !inputManager.enabled && inputManager.rules[id]?["choice"] == Keyboard.keep)
    }

    private static func pages() async {
        let c = appDelegate.controller!, window = c.window!
        window.setContentSize(window.contentMinSize)
        window.level = .floating
        window.orderFrontRegardless()
        await wait(0.35)
        let dash = c.dashboard!
        check(dash.refreshing && dash.samples > 0)
        for on in [false, true] {
            for (button, option) in zip(dash.checks, DashboardView.hardwareItems) {
                toggle(button, on)
                check(option.0.enabled == on)
            }
            check(dash.cards.count == (on ? 8 : 0))
            if !on {
                check(dash.parts.isEmpty)
                for (index, part) in [SystemStats.Part.cpu, .gpu, .disk, .memory, .network, .battery, .power, .fan].enumerated() {
                    let button = dash.checks[index]
                    toggle(button, true)
                    let expected: Set<SystemStats.Part> = part == .cpu ? [.cpu, .temperature] : part == .fan && SystemStats.fanlessAir ? [] : [part]
                    check(dash.parts == expected)
                    check(dash.cards.count == 1 && dash.cards.values.first?.frame.minX == 26)
                    toggle(button, false)
                    check(dash.parts.isEmpty && dash.cards.isEmpty)
                }
            }
        }
        await wait(1.4)
        check(dash.cards[.cpu]?.series.first?.values.isEmpty == false)
        for card in dash.cards.values {
            check(dash.bounds.contains(card.frame) && card.frame.height == 84 && card.frame.width < 180)
            check(!dash.cards.values.contains { $0 !== card && card.frame.intersects($0.frame) })
            check(card.accessibilityLabel() != nil)
        }
        let dashboardTicks = dash.ticks
        SessionActivity.shared.handle(SessionActivity.locked)
        await wait(1.2)
        check(!dash.refreshing && dash.ticks == dashboardTicks)
        SessionActivity.shared.handle(SessionActivity.unlocked)
        check(dash.refreshing && dash.ticks == dashboardTicks + 1)
        print("PASS dashboard selected hardware, bounds and CPU history")
        c.select(.general)
        await wait(0.1)
        check(c.general != nil && !dash.refreshing)
        general(c.general!)
        check(c.sidebar.numberOfRows == MainWindowController.Page.allCases.count)
        c.select(.clock)
        check(c.monitorSettings == nil)
        await clockPage(c.clockSettings!)
        c.select(.monitor)
        check(c.clockSettings == nil)
        await monitorPage(c.monitorSettings!)
        for _ in 0..<10 {
            c.select(.clock)
            check(c.clockSettings!.clockPreview.isHidden && c.monitorSettings == nil)
            c.select(.monitor)
            check(c.monitorSettings != nil && c.clockSettings == nil)
        }
        c.select(.clock)
        toggle(c.clockSettings!.clock, true)
        check(!c.clockSettings!.clockPreview.isHidden)
        c.select(.input)
        await input(c)
        c.select(.features)
        features(c.features!)
        c.select(.power)
        let power = c.power!
        // A covered window intentionally stops sampling. Establish visibility before timing the first two ticks.
        window.orderFrontRegardless()
        for _ in 0..<40 where !window.occlusionState.contains(.visible) || power.ticks < 2 { await wait(0.1) }
        print("Power page visible", window.occlusionState.contains(.visible), "timer", power.refreshing, "watcher", power.watching, "ticks", power.ticks)
        check(window.occlusionState.contains(.visible) && power.refreshing && power.watching && power.ticks >= 2)
        SessionActivity.shared.handle(SessionActivity.locked)
        check(!power.refreshing && !power.watching)
        SessionActivity.shared.handle(SessionActivity.unlocked)
        check(power.refreshing && power.watching)
        window.miniaturize(nil)
        await wait(1.2)
        check(window.isMiniaturized && !power.refreshing && !power.watching)
        appDelegate.showSettings()
        await wait(1.2)
        check(!window.isMiniaturized && power.refreshing && power.watching)
        c.select(.devices)
        check(!power.refreshing && !power.watching)
        let devices = c.devices!
        await wait(1)
        check(devices.refreshing && devices.watching && devices.usb != nil)
        for _ in 0..<60 where devices.bluetooth == nil { await wait(0.1) }
        if let devices = devices.bluetooth {
            print("Bluetooth connected", devices.count, "keyboards with battery", devices.filter { $0.symbol == "keyboard" && $0.battery != nil }.count)
        } else { print("Bluetooth report unavailable") }
        let usbCount = devices.usbReads, bluetoothCount = devices.bluetoothReads
        check(devices.refresh.superview === devices && devices.refresh.isEnabled)
        devices.refresh.performClick(nil)
        check(devices.usbReads == usbCount + 1 && devices.bluetoothReads == bluetoothCount + 1)
        for _ in 0..<100 where !devices.refresh.isEnabled { await wait(0.1) }
        check(devices.refresh.isEnabled && devices.usb != nil)
        SessionActivity.shared.handle(SessionActivity.locked)
        check(!devices.refreshing && !devices.watching)
        SessionActivity.shared.handle(SessionActivity.unlocked)
        check(devices.refreshing && devices.watching && devices.usbReads == usbCount + 2)
        print("PASS shared refresh USB and Bluetooth", devices.usb!.count, devices.bluetooth?.count ?? -1)
        let sample = #"{"SPBluetoothDataType":[{"device_connected":[{"Board":{"device_minorType":"Keyboard","device_batteryLevelMain":"0%"}},{"Headset":{"device_batteryLevelLeft":"42%","device_batteryLevelRight":"96%"}},{"Unknown":{"device_batteryLevelMain":"255%"}}],"device_not_connected":[{"Old":{}}]}]}"#
        let parsed = BluetoothDevice.connected(in: Data(sample.utf8))
        check(parsed?.count == 3 && parsed?[0].battery == "0%" && parsed?[1].battery == "左 42%  右 96%" && parsed?[2].battery == nil)
        let original = devices.showsHubs
        devices.toggleHubs()
        check(original != devices.showsHubs)
        devices.toggleHubs()
        func chart(in view: NSView) -> PowerFlow? {
            if let flow = view as? PowerFlow { return flow }
            for child in view.subviews {
                if let flow = chart(in: child) { return flow }
            }
            return nil
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for page in MainWindowController.Page.allCases {
                c.select(page)
                await wait(0.15)
                window.displayIfNeeded()
                if page == .power {
                    let flow = chart(in: c.detail)!
                    let image = flow.layer!.contents as! CGImage
                    check(image.width == Int(ceil(flow.bounds.width * window.backingScaleFactor)))
                    check(image.height == Int(ceil(flow.bounds.height * window.backingScaleFactor)))
                    check((image.dataProvider!.data! as Data).contains { $0 != 0 })
                }
                check(c.detail.subviews.count == 1 && c.detail.effectiveAppearance.isDark == (appearance == .darkAqua))
            }
        }
        check(!devices.refreshing && !devices.watching)
        window.level = .normal
        appDelegate.showAbout()
        check(AboutWindow.version != "—" && AboutWindow.buildTime != "未知")
        appDelegate.about?.cancelOperation(nil)
        check(appDelegate.about == nil)
        window.performClose(nil)
        await wait(0.4)
    }

    private static func cycles() async {
        let panel = PanelController.shared
        weak var previous: MainWindowController?
        weak var oldPower: PowerView?
        weak var oldEditor: InputEditor?
        weak var aboutContent: NSView?
        for iteration in 1...10 {
            check(appDelegate.controller == nil && NSApp.activationPolicy() == .accessory)
            appDelegate.showSettings()
            await wait(0.3)
            previous = appDelegate.controller
            previous?.window?.level = .floating
            previous?.window?.orderFrontRegardless()
            previous?.select(.input)
            oldEditor = previous?.editor
            previous?.select(.power)
            oldPower = previous?.power
            for _ in 0..<20 where oldPower?.watching != true { await wait(0.1) }
            check(oldPower?.watching == true)
            previous?.window?.level = .normal
            let ticks = panel.ticks
            panel.open(from: item.button)
            check(panel.isOpen && panel.showsClock && ticks == panel.ticks && !panel.watchingBattery)
            panel.toggle()
            check(panel.isOpen && !panel.showsClock && panel.ticks == ticks + 1 && panel.watchingBattery)
            panel.window?.cancelOperation(nil)
            check(!panel.isOpen && !panel.watchingBattery)
            let window = previous!.window!
            let close = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w",
                isARepeat: false, keyCode: 13)!
            check(NSApp.mainMenu!.performKeyEquivalent(with: close))
            await wait(0.5)
            appDelegate.showAbout()
            aboutContent = appDelegate.about?.contentView
            check(aboutContent != nil)
            appDelegate.about?.cancelOperation(nil)
            await wait(0.15)
            check(aboutContent == nil && appDelegate.about == nil)
            check(previous == nil && oldPower == nil && oldEditor == nil && panel.ticks == ticks + 1)
            var usage = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) }
            }
            check(result == 0)
            print("PASS: cycle", iteration, "footprint", usage.ri_phys_footprint)
            fflush(stdout)
        }
    }
}
