import Foundation
import IOKit

/// A connection to the system controller. Owners keep it only while they sample. Reads need no administrator rights.
/// The interface is undocumented, so every value is optional.
final class SMC {
    private var connection: io_connect_t = 0
    /// Whether a key holds a number this class can read. The type never changes, so it is asked only once.
    private var readable: [String: Bool] = [:]

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }
    deinit { IOServiceClose(connection) }

    /// Byte offsets in the 80-byte request: key 0, size 28, type 32, result 40, command 42, index 44, data 48.
    private func call(_ command: UInt8, _ key: String? = nil, size: UInt8 = 0, index: Int = 0) -> [UInt8]? {
        var request = [UInt8](repeating: 0, count: 80)
        if let key { request.replaceSubrange(0..<4, with: key.utf8.reversed()) }
        request[28] = size
        request[42] = command
        withUnsafeBytes(of: UInt32(index)) { request.replaceSubrange(44..<48, with: $0) }
        var reply = [UInt8](repeating: 0, count: 80), length = 80
        guard IOConnectCallStructMethod(connection, 2, request, 80, &reply, &length) == KERN_SUCCESS,
              length == 80, reply[40] == 0 else { return nil }
        return reply
    }
    func float(_ key: String) -> Double? {
        // Check the type first so a key with another format is never misread.
        if readable[key] == nil { readable[key] = call(9, key).map { $0[28] == 4 && $0[32..<36].elementsEqual("flt ".utf8.reversed()) } }
        guard readable[key] == true,
              let value = call(5, key, size: 4)?[48..<52].withUnsafeBytes({ $0.loadUnaligned(as: Float.self) }) else { return nil }
        return value.isFinite && value >= 0 && value < 1000 ? Double(value) : nil
    }
    // Only the first fan's actual speed. Cache the format for this SMC connection.
    private lazy var fanFormat: String? = {
        guard let info = call(9, "F0Ac") else { return nil }
        let type = String(decoding: info[32..<36].reversed(), as: UTF8.self)
        guard (type == "flt " && info[28] == 4) || (type == "fpe2" && info[28] == 2) else { return nil }
        return type
    }()

    static func rpm(_ bytes: ArraySlice<UInt8>, format: String) -> Int? {
        let value: Double
        switch (format, bytes.count) {
        case ("flt ", 4): value = Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        case ("fpe2", 2): value = Double(bytes.reduce(0) { ($0 << 8) | Int($1) }) / 4
        default: return nil
        }
        guard value.isFinite, (0...30000).contains(value) else { return nil }
        return Int(value.rounded())
    }

    func fanRPM() -> Int? {
        guard let format = fanFormat else { return nil }
        let size: UInt8 = format == "flt " ? 4 : 2
        guard let bytes = call(5, "F0Ac", size: size) else { return nil }
        return Self.rpm(bytes[48..<(48 + Int(size))], format: format)
    }

    /// All keys with a prefix. Keys are sorted, so a binary search avoids listing every one.
    func keys(_ prefix: String) -> [String] {
        guard let count = call(5, "#KEY", size: 4)?[48..<52].reduce(0, { $0 << 8 | Int($1) }) else { return [] }
        func name(_ index: Int) -> String? { call(8, index: index).map { String(decoding: $0[0..<4].reversed(), as: UTF8.self) } }
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            guard let key = name(middle) else { return [] }
            if key < prefix { low = middle + 1 } else { high = middle }
        }
        var result: [String] = []
        while low < count, let key = name(low), key.hasPrefix(prefix) { result.append(key); low += 1 }
        return result
    }
}

/// The CPU temperature from a single sensor, the same one everywhere in the app. The first reading compares the sensors on the
/// performance cores with the average over the chip and remembers their order. Later readings only ask the best one.
enum CPUSensor {
    private static let lock = NSLock()
    /// Best first. Nil before the first reading.
    private static var ranked: [String]?
    private static var current = 0
    static var name: String? { lock.withLock { ranked.flatMap { $0.isEmpty ? nil : $0[current] } } }

    static func read(_ smc: SMC) -> Double? {
        lock.withLock {
            if ranked == nil { ranked = rank(smc) }
            guard let ranked, !ranked.isEmpty else { return nil }
            if let value = valid(smc, ranked[current]) { return value }
            // Missing or implausible: move on to the next one.
            current = (current + 1) % ranked.count
            return valid(smc, ranked[current])
        }
    }
    private static func valid(_ smc: SMC, _ key: String) -> Double? { smc.float(key).flatMap { $0 > 10 && $0 < 130 ? $0 : nil } }
    private static func rank(_ smc: SMC) -> [String] {
        func values(_ prefix: String) -> [(key: String, value: Double)] { smc.keys(prefix).compactMap { key in valid(smc, key).map { (key, $0) } } }
        let efficiency = values("Te"), performance = values("Tp"), all = efficiency + performance
        guard !all.isEmpty else { return [] }
        let average = all.reduce(0) { $0 + $1.value } / Double(all.count)
        return (performance.isEmpty ? efficiency : performance).sorted { abs($0.value - average) < abs($1.value - average) }.map(\.key)
    }
}

/// Whole-machine power, which the controller refreshes about once a second.
/// The battery's own telemetry only refreshes about once a minute, too slow to compare with chip power.
struct LivePower: Equatable {
    var system: Double?, input: Double?, volts: Double?, amps: Double?
    static func read(_ smc: SMC? = SMC()) -> LivePower {
        LivePower(system: smc?.float("PSTR"), input: smc?.float("PDTR"), volts: smc?.float("VD0R"), amps: smc?.float("ID0R"))
    }
}
