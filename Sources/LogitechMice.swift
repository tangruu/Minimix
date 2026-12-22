import Foundation
import IOKit.hid

/// Battery and DPI of Logitech mice on a USB receiver or a cable, using Logitech's HID++ 2.0 protocol.
/// Function numbers follow Solaar, libratbag and the Linux driver hid-logitech-hidpp.
/// The mouse is not opened exclusively and none of its settings are changed.
final class LogitechMice: MouseModule {
    /// The only requests that are ever sent. Functions that change something are deliberately missing.
    static let allowed: [UInt16: Set<UInt8>] = [
        0x0000: [0x00, 0x10],        // find a feature, protocol version
        0x0005: [0x00, 0x10, 0x20],  // length of the name, name, type
        0x1000: [0x00],              // battery level
        0x1001: [0x00],              // battery voltage
        0x1004: [0x10],              // battery level, newer mice
        0x2201: [0x10, 0x20],        // possible and current DPI
        0x2202: [0x20, 0x50],        // possible and current DPI, newer mice
        0x8100: [0x20, 0x40, 0xB0]   // onboard mode, profile and DPI step
    ]
    /// What does not change while a mouse stays connected.
    private struct Known { var name: String, isMouse: Bool, features: [UInt16: UInt8], range: String? }
    private var known: [String: Known] = [:]

    func read(fresh: Bool) -> MouseReport {
        if fresh { known = [:] }
        var report = MouseReport()
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        // The vendor interface only, not the ones that carry movement and keys.
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x046D, kIOHIDPrimaryUsagePageKey: 0xFF00] as CFDictionary)
        for device in IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? [] { read(device, &report) }
        return report
    }

    private func read(_ device: IOHIDDevice, _ report: inout MouseReport) {
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0, receiver = product & 0xFF00 == 0xC500
        let opened = IOHIDDeviceOpen(device, 0)
        guard opened == kIOReturnSuccess else {
            if opened == kIOReturnNotPermitted { report.needsPermission = true }
            return
        }
        defer { IOHIDDeviceClose(device, 0) }
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &id)
        let link = HIDPP(device)
        defer { link.close() }
        var timeouts = 0
        // Up to six devices share a receiver. A device on a cable is number 255.
        for number in receiver ? [UInt8](1...6) : [0xFF] {
            let key = "logitech-\(id)-\(number)"
            // After two silent numbers the others are unlikely to exist, but keep asking the ones seen before.
            guard timeouts < 2 || known[key] != nil else { continue }
            link.number = number
            // Asking for the protocol version doubles as "are you awake?".
            switch link.ask(0x0000, 0, 0x10, [0, 0, 0x5A]) {
            case .data: break
            case .absent(let code):
                if code == 0x04 || code == 0x09 { report.silent.insert(key) }
                continue
            case .timeout: timeouts += 1; report.silent.insert(key); continue
            case .failed, .unsupported: continue
            }
            link.features = known[key]?.features ?? [:]
            if known[key] == nil {
                guard let name = name(link) else { report.silent.insert(key); continue }
                var type: UInt8 = 3
                if case .data(let r) = link.call(0x0005, 0x20) { type = r[0] }
                known[key] = Known(name: name, isMouse: type == 3 || type == 5, features: [:], range: nil)
            }
            guard var info = known[key], info.isMouse else { continue }
            var mouse = Mouse(key: key, name: info.name, connection: receiver ? "罗技无线接收器" : "USB 连接线")
            battery(link, &mouse)
            dpi(link, &mouse, &info)
            // Half a reading means it fell asleep or left. Keep the previous values instead.
            if link.lost { report.silent.insert(key); continue }
            info.features = link.features
            known[key] = info
            report.mice.append(mouse)
        }
    }

    private func name(_ link: HIDPP) -> String? {
        guard case .data(let length) = link.call(0x0005, 0x00) else { return nil }
        var text: [UInt8] = []
        while text.count < Int(length[0]) {
            guard case .data(let part) = link.call(0x0005, 0x10, [UInt8(text.count)]) else { return nil }
            text += part
        }
        return String(decoding: text.prefix(Int(length[0])).filter { $0 != 0 }, as: UTF8.self)
    }
    private func battery(_ link: HIDPP, _ mouse: inout Mouse) {
        if case .data(let r) = link.call(0x1004, 0x10) {
            mouse.battery = r[0] > 0 ? Int(r[0]) : nil
            mouse.batteryNote = r[1] & 8 != 0 ? "满" : r[1] & 4 != 0 ? "良好" : r[1] & 2 != 0 ? "低" : r[1] & 1 != 0 ? "很低" : nil
            mouse.charging = (1...4).contains(r[2])
        } else if case .data(let r) = link.call(0x1000, 0x00) {
            mouse.battery = r[0] > 0 ? Int(r[0]) : nil
            mouse.charging = (1...4).contains(r[2])
        } else if case .data(let r) = link.call(0x1001, 0x00) {
            mouse.batteryNote = String(format: "%.2f V", Double(HIDPP.word(r, 0)) / 1000)
            mouse.charging = r[2] & 0x80 != 0
        }
    }
    private func dpi(_ link: HIDPP, _ mouse: inout Mouse, _ info: inout Known) {
        func word(_ r: [UInt8], _ i: Int) -> Int { HIDPP.word(r, i) }
        // Zero stands for the default, which follows it.
        if case .data(let r) = link.call(0x2202, 0x50) {
            mouse.dpi = word(r, 1) != 0 ? word(r, 1) : word(r, 3)
            if info.range == nil { info.range = Self.describe(link.list(0x2202, 0x20, skip: 3)) }
        } else if case .data(let r) = link.call(0x2201, 0x20, [0]) {
            mouse.dpi = word(r, 1) != 0 ? word(r, 1) : word(r, 3)
            if info.range == nil { info.range = Self.describe(link.list(0x2201, 0x10, skip: 1)) }
        }
        guard mouse.dpi != nil else { return }
        mouse.dpiRange = info.range
        guard case .data(let mode) = link.call(0x8100, 0x20) else { return }
        if mode[0] == 2 { mouse.dpiSource = "由电脑软件控制" }
        if mode[0] == 1, case .data(let profile) = link.call(0x8100, 0x40), case .data(let step) = link.call(0x8100, 0xB0) {
            mouse.dpiSource = "板载配置 \(profile[1]) · 第 \(Int(step[0]) + 1) 档"
        }
    }

    // MARK: DPI lists

    /// Values one after another. A marker with a step size means "up to the next value".
    static func ranges(_ b: [UInt8]) -> [(low: Int, high: Int, step: Int)] {
        var out: [(low: Int, high: Int, step: Int)] = [], i = 0
        while HIDPP.word(b, i) != 0 {
            let value = HIDPP.word(b, i)
            if value >> 13 == 0b111 {
                let top = HIDPP.word(b, i + 2)
                guard let last = out.last, top > last.high else { break }
                if last.step == 0 { out.removeLast() }
                out.append((last.high, top, value & 0x1FFF))
                i += 4
            } else { out.append((value, value, 0)); i += 2 }
        }
        return out
    }
    static func describe(_ ranges: [(low: Int, high: Int, step: Int)]) -> String? {
        guard let first = ranges.first, let last = ranges.last else { return nil }
        let steps = Set(ranges.map(\.step))
        return first.low == last.high ? "\(first.low)" : "\(first.low)–\(last.high)" + (steps.count == 1 && steps.first! > 0 ? "，每档 \(steps.first!)" : "")
    }
}

/// One exchange at a time with a HID++ device. Belongs to the thread that creates it.
final class HIDPP {
    enum Reply { case data([UInt8]), failed(UInt8), absent(UInt8), unsupported, timeout }
    static func word(_ b: [UInt8], _ i: Int) -> Int { i + 1 < b.count ? Int(b[i]) << 8 | Int(b[i + 1]) : 0 }

    var number: UInt8 = 1 { didSet { features = [:]; lost = false } }
    /// Where the device keeps each feature. Zero means it does not have it.
    var features: [UInt16: UInt8] = [:]
    private(set) var lost = false
    private let device: IOHIDDevice
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var inbox: [[UInt8]] = []
    /// Marks our own requests among those of other programs.
    private let mark: UInt8 = 0x0B

    init(_ device: IOHIDDevice) {
        self.device = device
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { context, _, _, _, _, report, length in
            Unmanaged<HIDPP>.fromOpaque(context!).takeUnretainedValue().inbox.append(Array(UnsafeBufferPointer(start: report, count: length)))
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    }
    func close() {
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    }
    deinit { buffer.deallocate() }

    func ask(_ feature: UInt16, _ index: UInt8, _ function: UInt8, _ parameters: [UInt8] = []) -> Reply {
        guard LogitechMice.allowed[feature]?.contains(function) == true else { return .unsupported }
        var message = [UInt8](repeating: 0, count: 20)
        message.replaceSubrange(0..<4, with: [0x11, number, index, function | mark])
        for (i, value) in parameters.prefix(16).enumerated() { message[4 + i] = value }
        inbox.removeAll()
        guard IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x11, message, message.count) == kIOReturnSuccess else { lost = true; return .timeout }
        let end = Date().addingTimeInterval(1)
        while Date() < end {
            CFRunLoopRunInMode(.defaultMode, 0.1, true)
            while !inbox.isEmpty {
                let r = inbox.removeFirst()
                guard r.count >= 7, r[0] == 0x10 || r[0] == 0x11, r[1] == number else { continue }
                if r[2] == index, r[3] == function | mark { return .data(Array(r[4...]) + [UInt8](repeating: 0, count: 20 - min(20, r.count))) }
                if r[2] == 0xFF, r[3] == index, r[4] == function | mark { return .failed(r[5]) }
                // The receiver answers for a device it cannot reach.
                if r[2] == 0x8F, r[3] == index, r[4] == function | mark { lost = true; return .absent(r[5]) }
            }
        }
        lost = true
        return .timeout
    }
    func call(_ feature: UInt16, _ function: UInt8, _ parameters: [UInt8] = []) -> Reply {
        if lost { return .timeout }
        if features[feature] == nil {
            guard case .data(let r) = ask(0x0000, 0, 0x00, [UInt8(feature >> 8), UInt8(feature & 0xFF)]) else { return .timeout }
            features[feature] = r[0]
        }
        guard let index = features[feature], index != 0 else { return .unsupported }
        return ask(feature, index, function, parameters)
    }
    func list(_ feature: UInt16, _ function: UInt8, skip: Int) -> [(low: Int, high: Int, step: Int)] {
        var all: [UInt8] = [], last: [UInt8] = []
        for page in UInt8(0)..<16 {
            guard case .data(let r) = call(feature, function, [0, 0, page]), r != last else { break }
            last = r
            all += r.dropFirst(skip)
            if all.suffix(2) == [0, 0] { break }
        }
        return LogitechMice.ranges(all)
    }
}
