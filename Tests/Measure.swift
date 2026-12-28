import Cocoa

/// One fresh preferences domain per scenario. Keep the keyboard and mouse idle during a run.
@MainActor enum Measure {
    struct Sample {
        let at: TimeInterval
        let usage: rusage_info_v2
        let ticks: Int
        init(_ ticks: Int) {
            var info = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
                }
            }
            precondition(result == 0)
            at = ProcessInfo.processInfo.systemUptime
            usage = info
            self.ticks = ticks
        }
        var time: UInt64 { usage.ri_user_time + usage.ri_system_time }
    }

    private static func visitWindows() async throws {
        let panel = PanelController.shared
        appDelegate.showSettings()
        appDelegate.controller?.window?.orderFrontRegardless()
        for page in MainWindowController.Page.allCases {
            appDelegate.controller?.select(page)
            try await Task.sleep(for: .seconds(3))
        }
        appDelegate.controller?.window?.performClose(nil)
        try await Task.sleep(for: .seconds(1))
        panel.open(monitor: true)
        try await Task.sleep(for: .seconds(3))
        panel.close()
        Setting.clock.set(true); scheduleClock()
        panel.open(from: item.button)
        try await Task.sleep(for: .seconds(2))
        panel.close()
        Setting.clock.set(false); scheduleClock()
        appDelegate.showAbout()
        try await Task.sleep(for: .seconds(1))
        appDelegate.about?.cancelOperation(nil)
    }

    // Diagnostic only. Heap stats are separate from the steady-state CPU measurements.
    private static func recordHeap(_ stage: String) {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        print(stage, "pid", getpid(), "footprint", Sample(0).usage.ri_phys_footprint,
              "heap bytes in use", stats.size_in_use, "blocks", stats.blocks_in_use)
        fflush(stdout)
    }

    nonisolated static func start() {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("local.minimix.measure.") == true)
        Task { @MainActor in
            try await Task.sleep(for: .seconds(1))
            let mode = CommandLine.arguments.last!
            let bar = BarReadout.shared
            let panel = PanelController.shared
            switch mode {
            case "clock", "seconds":
                Setting.clock.set(true)
                Setting.seconds.set(mode == "seconds")
                scheduleClock()
            case "heapCycle":
                BarReadout.interval = 1
                Setting.barTemperature.set(true)
                Setting.barCPU.set(true)
                bar.update()
                try await Task.sleep(for: .seconds(8))
                recordHeap("cold")
                try await Task.sleep(for: .seconds(6))
                for cycle in 1...2 {
                    try await visitWindows()
                    try await Task.sleep(for: .seconds(6))
                    guard appDelegate.controller == nil, appDelegate.about == nil, !panel.isOpen else {
                        print("heapCycle INVALID: window still open")
                        exit(1)
                    }
                    recordHeap("closed-\(cycle)")
                    try await Task.sleep(for: .seconds(10))
                }
                print("heapCycle PASS 2 closed cycles")
                NSApp.terminate(nil)
                return
            case "warmCPU1":
                try await visitWindows()
                fallthrough
            case "cpu1", "cpu3", "all3", "all30":
                BarReadout.interval = ["cpu1", "warmCPU1"].contains(mode) ? 1 : mode == "all30" ? 30 : 3
                for entry in BarReadout.readouts where mode.hasPrefix("all") || [.barCPU, .barTemperature].contains(entry.setting) {
                    entry.setting.set(true)
                }
                bar.update()
            case "input":
                inputManager.rules = ["local.minimix.never-running": ["on":"1", "choice":Keyboard.remember]]
                prefs.set(true, forKey: "AutoInputEnabled")
                inputManager.configure()
            case "monitor": panel.open(monitor: true)
            case "dashboard", "power", "devices", "closed":
                appDelegate.showSettings()
                let controller = appDelegate.controller!
                controller.window?.level = .floating
                controller.window?.orderFrontRegardless()
                if mode == "power" { controller.select(.power) }
                if mode == "devices" { controller.select(.devices) }
                if mode == "closed" {
                    try await Task.sleep(for: .seconds(5))
                    controller.window?.performClose(nil)
                }
            case "memory1", "memory3", "memory10":
                BarReadout.enabled = false
                BarReadout.interval = Int(mode.dropFirst(6))!
                AlertMetric.memory.threshold = 99
                AlertMetric.memory.enabled = true
                bar.update()
            case "idle": break
            default: fatalError("Unknown measurement scenario")
            }

            @MainActor func count() -> Int {
                switch mode {
                case "monitor": return panel.ticks
                case "dashboard": return appDelegate.controller?.dashboard?.samples ?? -1
                case "power": return appDelegate.controller?.power?.ticks ?? -1
                case "devices": return MouseReader.shared.reads
                default: return bar.ticks
                }
            }
            try await Task.sleep(for: .seconds(8))
            let initial = Sample(count())
            try await Task.sleep(for: .seconds(61))
            let end = Sample(count())
            let seconds = end.at - initial.at
            var scale = mach_timebase_info_data_t()
            mach_timebase_info(&scale)
            let cpu = Double(end.time - initial.time) * Double(scale.numer) / Double(scale.denom) / 1e9 / seconds * 100
            let delta = end.ticks - initial.ticks
            let valid: Bool
            switch mode {
            case "cpu1", "warmCPU1":
                valid = appDelegate.controller == nil && appDelegate.about == nil && !panel.isOpen &&
                    !item.isVisible && bar.items.values.filter({ $0.isVisible }).count == 2 &&
                    bar.running && abs(Double(delta) - seconds) <= 1.5
            case "closed": valid = appDelegate.controller == nil
            case "clock", "seconds": valid = clockTimer?.isValid == true
            case "monitor": valid = panel.isOpen && delta >= 57
            case "dashboard", "power": valid = delta >= 57
            case "devices": valid = delta >= 10 && appDelegate.controller?.devices?.refreshing == true
            case "input": valid = inputManager.watching
            case "memory1", "memory3", "memory10":
                valid = !bar.isShown && bar.items.isEmpty && bar.running && bar.sampledParts == [.memory] &&
                    clockTimer == nil && appDelegate.controller == nil && !panel.isOpen &&
                    abs(Double(delta) - seconds / Double(BarReadout.interval)) <= 1.5
            case "idle": valid = !bar.running && clockTimer == nil && !bar.isShown
            default: valid = bar.running && delta >= max(1, Int(seconds) / BarReadout.interval - 1)
            }
            print(mode, valid ? "PASS" : "INVALID", String(format: "%.2f s %.4f%% %.2f MB", seconds, cpu, Double(end.usage.ri_phys_footprint) / 1e6),
                  "interrupts", end.usage.ri_interrupt_wkups - initial.usage.ri_interrupt_wkups,
                  "package", end.usage.ri_pkg_idle_wkups - initial.usage.ri_pkg_idle_wkups, "samples", delta)
            fflush(stdout)
            panel.close()
            NSApp.terminate(nil)
        }
    }
}
