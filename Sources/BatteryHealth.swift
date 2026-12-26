import Foundation

/// One shared snapshot per app launch. The system's maximum capacity is
/// independent of the charge percentage in live battery readings.
struct BatteryHealth {
    let cycles: Int?
    let maximumCapacity: Int?
    var cycleText: String { cycles.map { "\($0) 次" } ?? "—" }
    var capacityText: String { maximumCapacity.map { "\($0)%" } ?? "—" }

    private(set) static var current = BatteryHealth(cycles: nil, maximumCapacity: nil)
    private static var waiting: [() -> Void]? = []

    /// Main-thread registration for views opened before the startup read finishes.
    static func onLoad(_ update: @escaping () -> Void) {
        waiting?.append(update)
    }

    static func loadAtLaunch() {
        guard !started else { return }
        started = true
        DispatchQueue.global(qos: .utility).async {
            let result = read()
            DispatchQueue.main.async {
                let callbacks = waiting
                waiting = nil
                guard let result else { return }
                current = result
                callbacks?.forEach { $0() }
            }
        }
    }
    private static var started = false

    private static func read() -> BatteryHealth? {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        task.arguments = ["SPPowerDataType", "-json", "-timeout", "8"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? parse(data) : nil
    }

    static func parse(_ data: Data) -> BatteryHealth? {
        guard let report = try? JSONSerialization.jsonObject(with: data) as? Properties,
              let sources = report["SPPowerDataType"] as? [Properties],
              let battery = sources.first(where: { $0["_name"] as? String == "spbattery_information" }),
              let health = battery["sppower_battery_health_info"] as? Properties else { return nil }
        let count = health["sppower_battery_cycle_count"] as? Int
        var capacity: Int?
        if let raw = health["sppower_battery_health_maximum_capacity"] as? String,
           raw.hasSuffix("%"), let percent = Int(raw.dropLast().trimmingCharacters(in: .whitespaces)),
           (1...100).contains(percent) {
            capacity = percent
        }
        return BatteryHealth(cycles: count.flatMap { $0 >= 0 ? $0 : nil }, maximumCapacity: capacity)
    }
}
