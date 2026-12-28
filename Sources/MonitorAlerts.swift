import Cocoa
import UserNotifications

enum AlertMetric: String, CaseIterable {
    case temperature, cpu, gpu, memory, power

    var setting: Setting {
        switch self {
        case .temperature: return .barTemperature
        case .cpu: return .barCPU
        case .gpu: return .barGPU
        case .memory: return .barMemory
        case .power: return .barPower
        }
    }
    var readout: BarReadout.Readout { BarReadout.readouts.first { $0.setting == setting }! }
    var title: String { readout.title }
    var fahrenheit: Bool { self == .temperature && prefs.integer(forKey: Temperature.key) == 1 }
    var unit: String {
        switch self {
        case .temperature: return fahrenheit ? "°F" : "°C"
        case .power: return "W"
        default: return "%"
        }
    }
    var range: ClosedRange<Int> {
        switch self {
        case .temperature: return fahrenheit ? 32...248 : 0...120
        case .power: return 1...2000
        default: return 1...99
        }
    }
    private var key: String { "MonitorAlert." + rawValue }
    var enabled: Bool {
        get { prefs.bool(forKey: key) }
        nonmutating set { if enabled != newValue { prefs.set(newValue, forKey: key) } }
    }
    // Keep the actual threshold in Celsius even when the UI uses Fahrenheit.
    var limit: Double {
        get {
            let name = key + ".limit"
            let value = prefs.double(forKey: name)
            if prefs.object(forKey: name) != nil, value.isFinite, (0...2000).contains(value) { return value }
            return self == .temperature ? 40 : self == .power ? 30 : 90
        }
        nonmutating set { if limit != newValue { prefs.set(newValue, forKey: key + ".limit") } }
    }
    func display(_ number: Double) -> Double { fahrenheit ? number * 1.8 + 32 : number }
    var threshold: Int {
        get { Int(display(limit).rounded()) }
        nonmutating set {
            guard range.contains(newValue), newValue != threshold else { return }
            limit = fahrenheit ? (Double(newValue) - 32) / 1.8 : Double(newValue)
        }
    }
    func value(_ now: SystemSnapshot) -> Double? {
        switch self {
        case .temperature: return now.cpuTemperature
        case .cpu: return now.cpu.map { (1 - $0.idle) * 100 }
        case .gpu: return now.gpu.map { $0.device * 100 }
        case .memory: return now.memoryUsed.map { $0 / now.memoryTotal * 100 }
        case .power: return now.power
        }
    }
}

final class MonitorAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MonitorAlerts()
    private var limits: [AlertMetric: Double] = [:]
    private(set) var parts = Set<SystemStats.Part>()
    private var exceeded = Set<AlertMetric>()

    func configure() {
        var active: [AlertMetric: Double] = [:]
        for metric in AlertMetric.allCases where metric.enabled {
            active[metric] = metric.limit
        }
        parts = Set(active.keys.compactMap { $0.readout.part })
        exceeded = exceeded.filter { active[$0] == limits[$0] }
        limits = active
        if !active.isEmpty { UNUserNotificationCenter.current().delegate = self }
    }

    func check(_ now: SystemSnapshot, notify: (AlertMetric, Double) -> Void) {
        for (metric, limit) in limits {
            guard let value = metric.value(now), value.isFinite else { continue }
            if value <= limit + 1e-9 {
                exceeded.remove(metric)
            } else if exceeded.insert(metric).inserted {
                notify(metric, value)
            }
        }
    }

    func process(_ now: SystemSnapshot) {
        guard !limits.isEmpty else { return }
        check(now) { metric, value in
            let content = UNMutableNotificationContent()
            content.title = metric.title + "超过阈值"
            let actual = String(format: "%.1f", metric.display(value))
            content.body = "当前 \(actual)\(metric.unit)，设定阈值 \(metric.threshold)\(metric.unit)。"
            let request = UNNotificationRequest(identifier: "monitor." + metric.rawValue, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                guard error != nil else { return }
                DispatchQueue.main.async {
                    appDelegate.controller?.monitorSettings?.showAlertError("通知发送失败，请检查系统通知设置。")
                }
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
