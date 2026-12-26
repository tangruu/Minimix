import Foundation

// Run under leaks. Keep AppKit and other subsystems out of this ownership check.
@main enum ChipPowerCycles {
    static func main() async {
        for cycle in 1...20 {
            let supported = await withCheckedContinuation { continuation in
                ChipPower.shared.step("test") { _, ok, _ in continuation.resume(returning: ok) }
            }
            guard supported else {
                print("INVALID: IOReport unavailable")
                exit(1)
            }
            try? await Task.sleep(for: .milliseconds(100))
            let measured = await withCheckedContinuation { continuation in
                ChipPower.shared.step("test") { reading, _, _ in
                    continuation.resume(returning: reading?.cpu != nil)
                }
            }
            ChipPower.shared.endSteps("test")
            guard measured else {
                print("INVALID: no CPU reading in cycle", cycle)
                exit(1)
            }
        }
        // endSteps releases the subscription on a serial worker queue.
        try? await Task.sleep(for: .milliseconds(500))
        print("PASS: 20 chip power sessions with CPU readings")
    }
}
