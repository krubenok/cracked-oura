import Foundation

// Bluetooth Heart Rate Measurement (2A37). On this ring 0x04 means the
// sensor supports contact detection but has not established skin contact.
enum ContactPulse: Equatable {
    case waiting
    case bpm(Int)

    init?(_ data: Data) {
        let b = Array(data)
        guard let flags = b.first, flags & 0xe0 == 0 else { return nil }
        let wide = flags & 1 != 0
        let size = (wide ? 3 : 2) + (flags & 8 == 0 ? 0 : 2)
        if flags & 16 != 0 {
            guard b.count >= size + 2, (b.count - size).isMultiple(of: 2) else { return nil }
        } else if b.count != size {
            return nil
        }
        let value = Int(b[1]) | (wide ? Int(b[2]) << 8 : 0)
        self = flags & 6 == 6 && (1...255).contains(value) ? .bpm(value) : .waiting
    }
}
