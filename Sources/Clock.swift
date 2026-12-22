import Foundation

/// A time zone for the clock. An empty identifier is the one macOS is set to.
struct ClockZone: Equatable {
    let id: String
    static let system = ClockZone(id: ""), beijing = ClockZone(id: "Asia/Shanghai")
    static let choices: [ClockZone] = cities.map { ClockZone(id: $0.id) }
    private static let cities: [(id: String, name: String)] = [
        ("Asia/Shanghai", "北京"), ("Asia/Hong_Kong", "香港"), ("Asia/Taipei", "台北"), ("Asia/Tokyo", "东京"), ("Asia/Seoul", "首尔"),
        ("Asia/Singapore", "新加坡"), ("Asia/Kolkata", "新德里"), ("Asia/Dubai", "迪拜"), ("Europe/Moscow", "莫斯科"), ("Europe/Berlin", "柏林"),
        ("Europe/Paris", "巴黎"), ("Europe/London", "伦敦"), ("America/New_York", "纽约"), ("America/Chicago", "芝加哥"),
        ("America/Denver", "丹佛"), ("America/Los_Angeles", "洛杉矶"), ("Australia/Sydney", "悉尼"), ("Pacific/Auckland", "奥克兰")]

    var zone: TimeZone { id.isEmpty ? .current : TimeZone(identifier: id) ?? .current }
    private var city: String { Self.cities.first { $0.id == id }?.name ?? id }
    /// For the panel.
    var title: String { id.isEmpty ? "系统时间" : city + "时间" }
    var offset: String {
        let minutes = zone.secondsFromGMT() / 60, rest = abs(minutes) % 60
        return "GMT\(minutes < 0 ? "-" : "+")\(abs(minutes) / 60)\(rest == 0 ? "" : String(format: ":%02d", rest))"
    }
    /// For the clock panel: the zone, and for the second clock how far it is from the system time.
    var detail: String {
        guard !id.isEmpty else { return Self.systemName }
        let minutes = (zone.secondsFromGMT() - TimeZone.current.secondsFromGMT()) / 60, size = abs(minutes)
        guard size > 0 else { return offset + "，与系统时间相同" }
        return offset + "，\(minutes > 0 ? "快" : "慢") " + String(format: "%g 小时", Double(size) / 60)
    }
    var menuTitle: String { city + "（\(offset)）" }
    /// The time zone macOS is set to.
    static var systemName: String {
        let zone = TimeZone.current, style: TimeZone.NameStyle = zone.isDaylightSavingTime() ? .daylightSaving : .standard
        return (zone.localizedName(for: style, locale: Locale(identifier: "zh_CN")) ?? zone.identifier) + "（\(system.offset)）"
    }

    // Earlier versions stored "ClockSource" (system or beijing) and showed both in the panel while "display.dual" was on.
    private static let secondKey = "ClockSecondZone", choiceKey = "ClockShowsSecond", none = "none"
    private static var oldChoice: Bool { prefs.string(forKey: "ClockSource") != "system" }
    /// The optional second zone. The clock panel shows it below the system time.
    static var second: ClockZone? {
        get {
            if let id = prefs.string(forKey: secondKey) { return id == none ? nil : choices.first { $0.id == id } }
            return oldChoice || prefs.object(forKey: "display.dual") as? Bool ?? true ? beijing : nil
        }
        set { prefs.set(newValue?.id ?? none, forKey: secondKey) }
    }
    /// Which of the two the menu bar shows.
    static var showsSecond: Bool {
        get { second != nil && (prefs.object(forKey: choiceKey) as? Bool ?? oldChoice) }
        set { prefs.set(newValue, forKey: choiceKey) }
    }
    static var main: ClockZone { showsSecond ? second ?? system : system }
}
