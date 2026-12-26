import Foundation

/// Read only the connected section. The system report also contains unrelated pairing history.
struct BluetoothDevice: Equatable {
    let name: String
    let symbol: String
    let battery: String?

    static func connected(in data: Data) -> [Self]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]], !controllers.isEmpty else { return nil }
        var devices = [Self]()
        for controller in controllers {
            guard let list = controller["device_connected"] as? [[String: [String: Any]]] else { continue }
            for row in list {
                for (name, details) in row {
                    let type = (details["device_minorType"] as? String ?? "").lowercased()
                    let symbol: String
                    if type.contains("keyboard") { symbol = "keyboard" }
                    else if type.contains("mouse") { symbol = "computermouse" }
                    else if type.contains("trackpad") { symbol = "rectangle.and.hand.point.up.left" }
                    else if type.contains("head") { symbol = "headphones" }
                    else { symbol = "antenna.radiowaves.left.and.right" }
                    var levels = [String]()
                    for (key, title) in [("Main",""), ("Left","左 "), ("Right","右 "), ("Case","充电盒 ")] {
                        guard let raw = details["device_batteryLevel" + key],
                              let value = Int(String(describing: raw).trimmingCharacters(in: CharacterSet(charactersIn: " %"))),
                              (0...100).contains(value) else { continue }
                        levels.append(title + "\(value)%")
                    }
                    devices.append(Self(name: name, symbol: symbol, battery: levels.isEmpty ? nil : levels.joined(separator: "  ")))
                }
            }
        }
        return devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
