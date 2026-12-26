import Foundation
import IOKit

/// One mouse. Values a mouse does not report stay nil and are not shown.
struct Mouse: Equatable {
    /// Identifies the mouse while it stays connected.
    let key: String
    var name: String, connection: String
    var battery: Int?, batteryNote: String?, charging = false
    var dpi: Int?, dpiRange: String?, dpiSource: String?
    /// When the values were read, and whether the mouse answered the latest request.
    var read = Date(), answered = true

    var batteryText: String? { battery.map { "\($0)%" } ?? batteryNote }
    /// The first word, for the menu bar.
    var shortName: String { String((name.split(separator: " ").first.map(String.init) ?? name).prefix(8)) }
}

/// The result of asking one module.
struct MouseReport {
    var mice: [Mouse] = []
    /// Keys of mice that are connected but did not answer, usually because they sleep.
    var silent: Set<String> = []
    var needsPermission = false
}

/// A way to read mice. Add a brand by writing a module and listing it in `MouseReader.modules`.
/// Modules only read. They run on a background queue and must return within a few seconds.
protocol MouseModule {
    /// `fresh` asks for names and capabilities again instead of using what is already known.
    func read(fresh: Bool) -> MouseReport
}

/// Mice of any brand that report their battery to macOS, such as Magic Mouse.
struct SystemMice: MouseModule {
    func read(fresh: Bool) -> MouseReport {
        var iterator: io_iterator_t = 0, report = MouseReport()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDEventService"), &iterator) == KERN_SUCCESS else { return report }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func value(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() }
            guard let level = value("BatteryPercent") as? Int, value("PrimaryUsagePage") as? Int == 1, value("PrimaryUsage") as? Int == 2 else { continue }
            let name = value("Product") as? String ?? "鼠标"
            // Trackpads look like mice to macOS.
            guard !name.localizedCaseInsensitiveContains("trackpad"), !name.contains("触控板") else { continue }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &id)
            let transport = value("Transport") as? String ?? ""
            report.mice.append(Mouse(key: "system-\(id)", name: name, connection: transport.hasPrefix("Bluetooth") ? "蓝牙" : transport, battery: level))
        }
        return report
    }
}

/// Reads all mice in the background and keeps the last values of those that sleep. Used by the devices page and the menu bar.
final class MouseReader {
    static let shared = MouseReader()
    var modules: [MouseModule] = [SystemMice(), LogitechMice()]
    private(set) var mice: [Mouse] = []
    private(set) var needsPermission = false
    /// Something is connected that did not answer and was never read before.
    private(set) var hasUnknownSilent = false
    private(set) var reads = 0
    private let queue = DispatchQueue(label: "Minimix.MouseReader", qos: .utility)
    private var waiting: [() -> Void] = []
    private var again = false

    private var generation = 0

    func cancelPending() {
        generation &+= 1
        waiting.removeAll()
        again = false
    }

    /// Several requests at the same time share one reading.
    func read(fresh: Bool = false, _ done: @escaping () -> Void) {
        waiting.append(done)
        if waiting.count > 1 { again = again || fresh; return }
        start(fresh)
    }
    private func start(_ fresh: Bool) {
        reads += 1
        let modules = modules, request = generation
        queue.async { [self] in
            let reports = modules.map { $0.read(fresh: fresh) }
            DispatchQueue.main.async { [self] in
                guard request == generation else { return }
                merge(reports)
                if again { again = false; start(true); return }
                let callbacks = waiting
                waiting = []
                callbacks.forEach { $0() }
            }
        }
    }
    private func merge(_ reports: [MouseReport]) {
        let silent = reports.reduce(into: Set<String>()) { $0.formUnion($1.silent) }
        let kept = mice.filter { silent.contains($0.key) }.map { old in var old = old; old.answered = false; return old }
        hasUnknownSilent = silent.contains { key in !mice.contains { $0.key == key } }
        needsPermission = reports.contains(where: \.needsPermission)
        mice = (reports.flatMap(\.mice) + kept).sorted { ($0.name, $0.key) < ($1.name, $1.key) }
    }
}
