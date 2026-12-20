precondition(ContactPulse(Data([6, 72])) == .bpm(72))
precondition(ContactPulse(Data([7, 92, 0])) == .bpm(92))
precondition(ContactPulse(Data([30, 80, 1, 0, 2, 1])) == .bpm(80))
precondition(ContactPulse(Data([4, 75])) == .waiting)
precondition(ContactPulse(Data([0, 75])) == .waiting)
precondition(ContactPulse(Data([6, 0])) == .waiting)
precondition(ContactPulse(Data([7, 30, 1])) == .waiting)
for bad: [UInt8] in [[], [6], [7, 72], [6, 72, 0], [0x86, 72], [22, 72], [22, 72, 2], [14, 72]] {
    precondition(ContactPulse(Data(bad)) == nil)
}
print("Live pulse contact, widths, optional fields and incomplete data passed")
