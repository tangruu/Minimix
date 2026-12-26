import Foundation

/// CPU, GPU, memory and Neural Engine power from the chip's energy counters.
/// Uses the system's undocumented IOReport library, so no administrator rights or helper are needed.
/// Counters only give power as a difference between two samples. The open panel and the visible power page call `step`
/// once a second, and each sample is reused as the start of the next interval. Nothing runs otherwise.
final class ChipPower {
    struct Reading: Equatable { var cpu: Double?, gpu: Double?, memory: Double?, neural: Double? }
    static let shared = ChipPower()

    private typealias Channels = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias Subscribe = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<AnyObject>?
    private typealias Sample = @convention(c) (AnyObject, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Delta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Text = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Value = @convention(c) (CFDictionary, Int32) -> Int64
    private struct Library {
        let channels: Channels, subscribe: Subscribe, sample: Sample, delta: Delta, name: Text, unit: Text, value: Value
        init?() {
            guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY) else { return nil }
            func load<T>(_ symbol: String, _ type: T.Type) -> T? {
                dlsym(handle, symbol).map { unsafeBitCast($0, to: type) }
            }
            guard let channels = load("IOReportCopyChannelsInGroup", Channels.self),
                  let subscribe = load("IOReportCreateSubscription", Subscribe.self),
                  let sample = load("IOReportCreateSamples", Sample.self),
                  let delta = load("IOReportCreateSamplesDelta", Delta.self),
                  let name = load("IOReportChannelGetChannelName", Text.self),
                  let unit = load("IOReportChannelGetUnitLabel", Text.self),
                  let value = load("IOReportSimpleGetIntegerValue", Value.self) else { return nil }
            (self.channels, self.subscribe, self.sample) = (channels, subscribe, sample)
            (self.delta, self.name, self.unit, self.value) = (delta, name, unit, value)
        }
    }
    private struct Session { let subscription: AnyObject; let channels: CFMutableDictionary }

    private let queue = DispatchQueue(label: "Minimix.ChipPower", qos: .utility)
    // Used on `queue` only.
    private lazy var library = Library()
    private var session: Session?
    private var smc: SMC?
    private var previous: [String: (data: CFDictionary, time: DispatchTime)] = [:]

    /// One sample for a page that calls this every second. The reading covers the time since the last call,
    /// and is nil on the first call or after a pause.
    func step(_ key: String, _ done: @escaping (_ reading: Reading?, _ supported: Bool, _ live: LivePower) -> Void) {
        queue.async { [self] in
            let now = sample().map { (data: $0, time: DispatchTime.now()) }
            var reading: Reading?
            if let now, let previous = previous[key], now.time.uptimeNanoseconds - previous.time.uptimeNanoseconds < 3_000_000_000 {
                reading = difference(previous, now)
            }
            previous[key] = now
            if smc == nil { smc = SMC() }
            let live = LivePower.read(smc)
            DispatchQueue.main.async { done(reading, now != nil, live) }
        }
    }
    /// Drops the sample kept between steps, and both system connections once nobody is left.
    func endSteps(_ key: String) {
        queue.async { [self] in
            previous[key] = nil
            if previous.isEmpty { (session, smc) = (nil, nil) }
        }
    }

    private static func kind(_ name: String) -> WritableKeyPath<Reading, Double?>? {
        // Multi-die chips prefix names, for example "DIE_0_CPU Energy".
        if name.hasSuffix("CPU Energy") { return \.cpu }
        if name.hasSuffix("GPU Energy") { return \.gpu }
        if name.hasPrefix("DRAM") { return \.memory }
        if name.hasPrefix("ANE") { return \.neural }
        return nil
    }
    private func open(_ library: Library) -> Session? {
        guard let all = library.channels("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue() else { return nil }
        // Subscribe only to the few channels shown instead of every core and cache counter.
        let dictionary = all as NSMutableDictionary
        let wanted = (dictionary["IOReportChannels"] as? [NSDictionary] ?? []).filter {
            Self.kind(library.name($0 as CFDictionary)?.takeUnretainedValue() as String? ?? "") != nil
        }
        guard !wanted.isEmpty else { return nil }
        dictionary["IOReportChannels"] = NSMutableArray(array: wanted)
        var subscribed: Unmanaged<CFMutableDictionary>?
        // IOReportCreateSubscription returns two owned references. Consume both
        // before checking for failure, including any partial result.
        let subscription = library.subscribe(nil, all, &subscribed, 0, nil)?.takeRetainedValue()
        let channels = subscribed?.takeRetainedValue()
        guard let subscription, let channels else { return nil }
        return Session(subscription: subscription, channels: channels)
    }
    private func sample() -> CFDictionary? {
        guard let library else { return nil }
        if session == nil { session = open(library) }
        guard let session else { return nil }
        return library.sample(session.subscription, session.channels, nil)?.takeRetainedValue()
    }
    private func difference(_ start: (data: CFDictionary, time: DispatchTime), _ end: (data: CFDictionary, time: DispatchTime)) -> Reading? {
        guard let library else { return nil }
        let seconds = Double(end.time.uptimeNanoseconds - start.time.uptimeNanoseconds) / 1e9
        guard seconds > 0, let delta = library.delta(start.data, end.data, nil)?.takeRetainedValue() as NSDictionary?,
              let channels = delta["IOReportChannels"] as? [NSDictionary] else { return nil }
        var reading = Reading()
        for channel in channels {
            let channel = channel as CFDictionary
            guard let path = Self.kind(library.name(channel)?.takeUnretainedValue() as String? ?? "") else { continue }
            let scale: Double
            switch (library.unit(channel)?.takeUnretainedValue() as String? ?? "").trimmingCharacters(in: .whitespaces) {
            case "mJ": scale = 1e-3
            case "uJ", "µJ": scale = 1e-6
            case "nJ": scale = 1e-9
            default: continue
            }
            let energy = library.value(channel, 0)
            guard energy >= 0 else { continue }
            reading[keyPath: path] = (reading[keyPath: path] ?? 0) + Double(energy) * scale / seconds
        }
        return reading == Reading() ? nil : reading
    }
}
