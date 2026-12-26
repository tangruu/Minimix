import Cocoa

/// Real lock mode only observes events. The user locks and unlocks the Mac.
@MainActor final class LockMeasure: NSObject {
    private static let shared = LockMeasure()
    private let bar = BarReadout.shared
    private var startSample: Measure.Sample?
    private var measured = false
    private var ready = false
    private var deadline: Task<Void, Never>?
    private var valid = false

    nonisolated static func start() {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("local.minimix.measure.") == true)
        Task { @MainActor in await shared.run() }
    }

    private func log(_ state: String) {
        print(state, "ticks", bar.ticks, "sampling", bar.running, "clock", clockTimer != nil,
              "input", inputManager.watching, "uptime", ProcessInfo.processInfo.systemUptime)
        fflush(stdout)
    }

    private func run() async {
        try? await Task.sleep(for: .seconds(1))
        inputManager.rules = ["local.minimix.unmatched": ["on": "1", "choice": Keyboard.remember]]
        prefs.set(true, forKey: "AutoInputEnabled")
        inputManager.configure()
        Setting.clock.set(true)
        Setting.seconds.set(true)
        scheduleClock()
        BarReadout.interval = 1
        Setting.barTemperature.set(true)
        Setting.barCPU.set(true)
        bar.update()
        let real = CommandLine.arguments.last == "real"
        if real {
            let center = DistributedNotificationCenter.default()
            for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
                center.addObserver(self, selector: #selector(event), name: .init(name), object: nil,
                                   suspensionBehavior: .deliverImmediately)
            }
        }
        try? await Task.sleep(for: .seconds(8))
        log("WARM")
        let initial = Measure.Sample(bar.ticks)
        try? await Task.sleep(for: .seconds(61))
        report("awake", initial)
        ready = true
        if real {
            log("READY")
            resetDeadline()
        } else {
            #if !LOCK_BASELINE
            SessionActivity.shared.handle(SessionActivity.locked)
            #endif
            begin()
            try? await Task.sleep(for: .seconds(61))
            end()
            #if !LOCK_BASELINE
            SessionActivity.shared.handle(SessionActivity.unlocked)
            #endif
        }
    }

    private func resetDeadline() {
        deadline?.cancel()
        deadline = Task {
            try? await Task.sleep(for: .seconds(600))
            if !Task.isCancelled { self.log("TIMEOUT"); NSApp.terminate(nil) }
        }
    }

    @objc private func event(_ note: Notification) {
        guard ready else { return }
        if note.name.rawValue == "com.apple.screenIsLocked" { begin() }
        else { end() }
    }

    private func begin() {
        guard startSample == nil else { return }
        startSample = Measure.Sample(bar.ticks)
        log("LOCK")
        if CommandLine.arguments.last == "real" {
            resetDeadline()
            // Sample before the unlock callback can restart the menu bar.
            Task {
                try? await Task.sleep(for: .seconds(61))
                guard self.ready, let sample = self.startSample else { return }
                self.log("still-locked")
                self.report("locked", sample)
                self.measured = true
            }
        }
        DispatchQueue.main.async { self.log("locked-state") }
    }

    private func end() {
        guard let initial = startSample else { return }
        ready = false
        deadline?.cancel()
        log("UNLOCK")
        if !measured {
            report("locked", initial)
            if CommandLine.arguments.last == "real" { valid = false }
        }
        let ticks = bar.ticks
        DispatchQueue.main.async { self.log("unlock-state") }
        Task {
            try? await Task.sleep(for: .seconds(4))
            self.log("resumed")
            let ok = self.valid && self.bar.ticks > ticks && self.bar.running && clockTimer != nil && inputManager.watching
            print(ok ? "LOCK TEST PASS" : "LOCK TEST INVALID")
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    private func report(_ label: String, _ a: Measure.Sample) {
        let b = Measure.Sample(bar.ticks)
        let dt = b.at - a.at
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        let cpu = Double(b.time - a.time) * Double(scale.numer) / Double(scale.denom) / 1e9 / dt * 100
        let count = b.ticks - a.ticks
        print(label, String(format: "%.2fs %.4f%% %.2fMB", dt, cpu, Double(b.usage.ri_phys_footprint) / 1e6),
              "interrupts", b.usage.ri_interrupt_wkups - a.usage.ri_interrupt_wkups, "ticks", count)
        if label == "awake" { valid = dt >= 60 && abs(dt - Double(count)) < 2 }
        else {
            valid = valid && dt >= 60
            #if !LOCK_BASELINE
            valid = valid && count == 0
            #endif
        }
        fflush(stdout)
    }
}
