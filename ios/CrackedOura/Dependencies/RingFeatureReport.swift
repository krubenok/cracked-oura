import Foundation

/// Read-only status for named sensor features. No feature mode changes.
/// Keep this separate from the event payload and the shared widget store.
struct RingFeatureReport {
    static let features: [(UInt8, String)] = [
        (4, "Blood oxygen"), (2, "Daytime heart rate"), (3, "Exercise heart rate"),
        (8, "Resting heart rate"), (11, "Step counter"), (13, "CVA optical sampler"),
        (16, "Ambient light")
    ]
    private(set) var lines: [String] = []
    private var index = 0

    var next: Data? {
        guard index < Self.features.count else { return nil }
        return Data([0x2f, 2, 0x20, Self.features[index].0])
    }

    mutating func receive(_ bytes: [UInt8]) -> Bool {
        guard index < Self.features.count, bytes.count == 8,
              bytes.prefix(3).elementsEqual([0x2f, 6, 0x21]),
              bytes[3] == Self.features[index].0 else { return false }
        let mode: String
        switch bytes[4] {
        case 0: mode = "Off"
        case 1: mode = "Automatic"
        case 2: mode = "Requested"
        case 3: mode = "Subscription requested"
        default: mode = "Unknown"
        }
        let codes = bytes[4...7].map { String(format: "%02x", $0) }.joined(separator: " ")
        lines.append("\(Self.features[index].1) · \(mode) (\(codes))")
        index += 1
        return true
    }
}
