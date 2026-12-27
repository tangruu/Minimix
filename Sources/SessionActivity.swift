import Cocoa

/// One main-thread state for the app lifetime. Visibility alone does not tell
/// us whether the user has unlocked the Mac after waking the display.
final class SessionActivity: NSObject {
    static let shared = SessionActivity()
    static let changed = Notification.Name("MinimixSessionActivityChanged")
    static let locked = Notification.Name("com.apple.screenIsLocked")
    static let unlocked = Notification.Name("com.apple.screenIsUnlocked")
    private var pauses = Set<Notification.Name>()
    var paused: Bool { !pauses.isEmpty }

    private let events: [(Notification.Name, Notification.Name)] = [
        (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
        (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
        (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)
    ]

    private override init() {
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        for (pause, resume) in events {
            for name in [pause, resume] {
                center.addObserver(self, selector: #selector(receive), name: name, object: nil)
            }
        }
        for name in [Self.locked, Self.unlocked] {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(receive),
                name: name, object: nil, suspensionBehavior: .deliverImmediately)
        }
        // A login launch or restart may happen while the session is locked.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { pauses.insert(Self.locked) }
        if session?["kCGSSessionOnConsoleKey"] as? Bool == false { pauses.insert(NSWorkspace.sessionDidResignActiveNotification) }
    }

    @objc private func receive(_ note: Notification) {
        let name = note.name
        if Thread.isMainThread { handle(name) }
        else { DispatchQueue.main.async { self.handle(name) } }
    }

    func handle(_ name: Notification.Name) {
        let wasPaused = paused
        if name == Self.locked { pauses.insert(Self.locked) }
        else if name == Self.unlocked { pauses.remove(Self.locked) }
        else if let (pause, _) = events.first(where: { $0.0 == name || $0.1 == name }) {
            if name == pause { pauses.insert(pause) } else { pauses.remove(pause) }
        }
        guard paused != wasPaused else { return }
        if paused {
            PanelController.shared.close()
            MouseReader.shared.cancelPending()
        }
        if WindowSwitcher.enabled {
            if paused {
                WindowSwitcher.dismiss()
                HotKey.windows.unregister()
            } else {
                HotKey.windows.restore()
            }
        }
        inputManager.configure()
        MenuBarActivity.visibilityChanged()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
