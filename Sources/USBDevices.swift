import Foundation
import IOKit
import IOKit.usb

/// What macOS knows about a connected USB device. Serial numbers are never read.
struct USBDevice: Equatable {
    let id: UInt64
    let name: String, vendor: String?, kind: String, symbol: String
    let bitsPerSecond: Double?
    /// The most the device says it may draw. This is not a measurement.
    let requestedMilliamps: Int?
    let isHub: Bool

    var speed: String? {
        guard let bits = bitsPerSecond, bits > 0 else { return nil }
        return bits < 1e9 ? String(format: "%g Mb/s", bits / 1e6) : String(format: "%g Gb/s", bits / 1e9)
    }

    static func all() -> [USBDevice] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var devices: [USBDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &id)
            func value(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() }
            func text(_ key: String) -> String? {
                guard let text = (value(key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
                return text
            }
            let hub = value("bDeviceClass") as? Int == 9, (kind, symbol) = hub ? ("集线器", "point.3.connected.trianglepath.dotted") : kind(of: service)
            devices.append(USBDevice(id: id, name: text("USB Product Name") ?? text("kUSBProductString") ?? "未命名设备",
                                     vendor: text("USB Vendor Name") ?? text("kUSBVendorString"), kind: kind, symbol: symbol,
                                     bitsPerSecond: (value("UsbLinkSpeed") as? NSNumber)?.doubleValue, requestedMilliamps: requested(service), isHub: hub))
        }
        return devices.sorted { ($0.isHub ? 1 : 0, $0.name.lowercased(), $0.id) < ($1.isHub ? 1 : 0, $1.name.lowercased(), $1.id) }
    }

    /// The type follows from the classes of the device's interfaces.
    private static func kind(of device: io_service_t) -> (String, String) {
        var iterator: io_iterator_t = 0, mouse = false, keyboard = false, classes = Set<Int>()
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS else { return ("USB 设备", "cable.connector") }
        defer { IOObjectRelease(iterator) }
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            func number(_ key: String) -> Int? { IORegistryEntryCreateCFProperty(child, key as CFString, nil, 0)?.takeRetainedValue() as? Int }
            guard let type = number("bInterfaceClass") else { continue }
            classes.insert(type)
            if type == 3 { mouse = mouse || number("bInterfaceProtocol") == 2; keyboard = keyboard || number("bInterfaceProtocol") == 1 }
        }
        // Receivers and gaming mice or keyboards often present both.
        if mouse && keyboard { return ("键鼠设备", "keyboard") }
        if mouse { return ("鼠标", "computermouse") }
        if keyboard { return ("键盘", "keyboard") }
        for (type, name, symbol) in [(8, "存储设备", "externaldrive"), (14, "摄像头", "video"), (1, "音频设备", "hifispeaker"), (7, "打印机", "printer"),
                                     (6, "相机或手机", "camera"), (2, "网络或通信设备", "network"), (10, "网络或通信设备", "network"),
                                     (224, "无线适配器", "antenna.radiowaves.left.and.right"), (11, "读卡器", "creditcard"), (3, "输入或控制设备", "slider.horizontal.3")]
        where classes.contains(type) { return (name, symbol) }
        return ("USB 设备", "cable.connector")
    }

    /// From the configuration descriptor that macOS already holds. The device is neither opened nor contacted.
    private static func requested(_ service: io_service_t) -> Int? {
        func uuid(_ text: String) -> CFUUID { CFUUIDCreateFromString(nil, text as CFString) }
        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?, score: Int32 = 0
        // kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID and kIOUSBDeviceInterfaceID are C macros.
        guard IOCreatePlugInInterfaceForService(service, uuid("9DC7B780-9EC0-11D4-A54F-000A27052861"), uuid("C244E858-109C-11D4-91D4-0050E4C6426F"), &plugin, &score) == KERN_SUCCESS,
              let plugin, let functions = plugin.pointee?.pointee else { return nil }
        defer { IODestroyPlugInInterface(plugin) }
        var raw: LPVOID?
        guard functions.QueryInterface(plugin, CFUUIDGetUUIDBytes(uuid("5C8187D0-9EF3-11D4-8B45-000A27052861")), &raw) == S_OK, let raw else { return nil }
        let device = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface>.self)
        defer { _ = device.pointee.pointee.Release(raw) }
        var descriptor: IOUSBConfigurationDescriptorPtr?, speed: UInt8 = 0
        guard device.pointee.pointee.GetConfigurationDescriptorPtr(raw, 0, &descriptor) == kIOReturnSuccess, let descriptor,
              device.pointee.pointee.GetDeviceSpeed(raw, &speed) == kIOReturnSuccess else { return nil }
        // USB 3 counts in steps of 8 mA, earlier versions in steps of 2 mA.
        return Int(descriptor.pointee.MaxPower) * (speed >= 3 ? 8 : 2)
    }
}

/// Reports when a USB device is connected or removed. A dock brings many at once, so changes are collected for a moment.
final class USBWatcher {
    private let port = IONotificationPortCreate(kIOMainPortDefault)
    private var iterators: [io_iterator_t] = []
    private var pending: DispatchWorkItem?
    private let changed: () -> Void

    init(_ changed: @escaping () -> Void) {
        self.changed = changed
        IONotificationPortSetDispatchQueue(port, .main)
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, event, IOServiceMatching("IOUSBHostDevice"), { context, iterator in
                USBWatcher.drain(iterator)
                Unmanaged<USBWatcher>.fromOpaque(context!).takeUnretainedValue().collect()
            }, Unmanaged.passUnretained(self).toOpaque(), &iterator) == KERN_SUCCESS else { continue }
            // Reading the present devices arms the notification.
            Self.drain(iterator)
            iterators.append(iterator)
        }
    }
    deinit {
        pending?.cancel()
        iterators.forEach { IOObjectRelease($0) }
        IONotificationPortDestroy(port)
    }
    private static func drain(_ iterator: io_iterator_t) { while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) } }
    private func collect() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.changed() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }
}
