import Foundation

/// Allows one running Minimix per user, wherever its copies are. The running one owns a named port, which macOS frees when
/// the process ends, even after a crash. A second one asks it to open the main window and quits. Waiting for that costs nothing.
enum SingleInstance {
    private static var port: CFMessagePort?
    private static let show: Int32 = 1, quiet: Int32 = 2

    /// Returns false when this process should quit.
    static func claim(quietly: Bool) -> Bool {
        let name = (Bundle.main.bundleIdentifier ?? "Minimix") + ".instance" as CFString
        // An instance that is just quitting frees the port a moment later, so try for a few seconds.
        for _ in 0..<25 {
            var context = CFMessagePortContext()
            if let new = CFMessagePortCreateLocal(nil, name, { _, message, _, _ in
                if message == SingleInstance.show { DispatchQueue.main.async { appDelegate.showSettings() } }
                return nil
            }, &context, nil) {
                port = new
                CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, new, 0), .commonModes)
                return true
            }
            if let other = CFMessagePortCreateRemote(nil, name),
               CFMessagePortSendRequest(other, quietly ? quiet : show, nil, 1, 1, CFRunLoopMode.defaultMode.rawValue, nil) == kCFMessagePortSuccess { return false }
            usleep(200_000)
        }
        // It exists but does not answer. Two at once would be worse than none.
        return false
    }
    /// Lets a new instance start while this one is still quitting.
    static func release() {
        if let port { CFMessagePortInvalidate(port) }
        port = nil
    }
}
