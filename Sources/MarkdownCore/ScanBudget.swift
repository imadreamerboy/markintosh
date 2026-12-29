import Foundation

/// Limit both the number of in-flight Vision requests and the bytes in
/// their source images. A single renderer supplies the images.
struct ScanBudget {
    let requests: Int
    let bytes: Int

    init(processors: Int = ProcessInfo.processInfo.activeProcessorCount,
         memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
         lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) {
        let gib = memory >> 30
        let capacity = gib >= 24 ? 6 : gib >= 16 ? 4 : 2
        requests = lowPower ? 2 : min(capacity, max(2, processors - 2))
        bytes = (gib >= 24 ? 72 : gib >= 16 ? 48 : 32) * 1_048_576
    }

    private var active: [Int: (bytes: Int, slots: Int)] = [:]
    private(set) var used = 0
    private var occupied = 0

    var full: Bool { occupied >= requests }
    func fits(_ size: Int, slots: Int = 1) -> Bool {
        occupied + slots <= requests && (active.isEmpty || size <= bytes - used)
    }

    mutating func reserve(_ size: Int, slots: Int = 1, for index: Int) {
        active[index] = (size, slots)
        used += size
        occupied += slots
    }

    mutating func finish(_ index: Int) {
        if let job = active.removeValue(forKey: index) {
            used -= job.bytes
            occupied -= job.slots
        }
    }
}
