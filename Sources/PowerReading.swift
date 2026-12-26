import Foundation

/// One snapshot of the battery and power telemetry, shared by the panel and the power page.
struct PowerReading {
    let available: Bool
    let plugged: Bool?
    let chargeStatus: String
    let status: String
    let level: String
    /// Battery current in mA. Positive while charging.
    let current: Double?
    let voltage: Double?
    let temperature: Double?
    let input: Double?
    let inputVolts: Double?
    let inputAmps: Double?
    let wall: Double?
    let system: Double?
    let cycles: Int?
    let ratedCycles: Int?
    /// The battery is neither charging nor discharging enough to show.
    let idle: Bool

    /// `live` replaces the slower whole-machine telemetry where it is available.
    init(_ data: Properties, _ live: LivePower = LivePower()) {
        func number(_ value: Any?, _ scale: Double) -> Double? {
            (value as? NSNumber).map { Double($0.int64Value) / scale }
        }
        available = !data.isEmpty
        plugged = data["ExternalConnected"] as? Bool
        let charging = data["IsCharging"] as? Bool == true
        let full = data["FullyCharged"] as? Bool == true
        if charging { chargeStatus = "充电中" }
        else if plugged == false { chargeStatus = "电池供电" }
        else if full { chargeStatus = "已充满" }
        else if plugged == true { chargeStatus = "未充电" }
        else { chargeStatus = "状态未知" }
        status = plugged == true && !charging && !full ? "已接电，未充电" : chargeStatus
        if let now = data["CurrentCapacity"] as? Double, let max = data["MaxCapacity"] as? Double, max > 0 {
            level = String(format: "%.0f%%", min(100, Swift.max(0, now * 100 / max)))
        } else { level = "—" }
        current = ((data["InstantAmperage"] ?? data["Amperage"]) as? NSNumber).map { Double($0.int32Value) }
        voltage = number(data["Voltage"], 1000)
        // Match chargestat's Temperature scale (hundredths of a degree).
        temperature = number(data["Temperature"], 100)

        let telemetry = data["PowerTelemetryData"] as? Properties
        // The input telemetry can keep its last value after the charger is unplugged.
        let supply = plugged == false ? nil : telemetry
        var volts = number(supply?["SystemVoltageIn"], 1000)
        var amps = number(supply?["SystemCurrentIn"], 1000)
        var watts = number(supply?["SystemPowerIn"], 1000)
        if plugged != false, let input = live.input, input > 0 { (watts, volts, amps) = (input, live.volts, live.amps) }
        if watts == nil, let volts, let amps { watts = volts * amps }
        (inputVolts, inputAmps, input) = (volts, amps, watts)
        let loss = number(supply?["AdapterEfficiencyLoss"], 1000)
        wall = watts.flatMap { watts in loss.map { watts + $0 } }
        // The controller's system value trails its input value by about a second. With an idle battery they are the same power.
        let still: Bool
        if let current, let voltage { still = abs(voltage * current / 1000) < 0.05 } else { still = false }
        idle = still
        cycles = data["CycleCount"] as? Int
        ratedCycles = data["DesignCycleCount9C"] as? Int
        let load = live.system ?? number(telemetry?["SystemLoad"], 1000)
        system = plugged == true && still && live.input ?? 0 > 0 ? live.input : load
    }

    var flow: String {
        guard let current else { return "—" }
        return current < 0 ? "放电" : current > 0 ? "充电" : "空闲"
    }
    /// Battery power from its own current and voltage. Positive while charging.
    var charge: Double? { current.flatMap { current in voltage.map { $0 * current / 1000 } } }
    var inputDetail: String? {
        guard let inputAmps, let inputVolts else { return nil }
        return String(format: "%.2f A @ %.1f V", inputAmps, inputVolts)
    }
}

extension ChipPower.Reading {
    static func watts(_ value: Double) -> String { String(format: value < 10 ? "%.2f W" : "%.1f W", value) }
}
