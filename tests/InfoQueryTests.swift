// Run with: cat scanner.swift tests/InfoQueryTests.swift | swift -D PROBE_TESTS -
let version = Data([9, 18, 1, 2, 3, 2, 7, 0, 8, 9, 10, 11, 12, 13, 20, 21, 22, 23, 24, 25])
let expected = InfoQuery.Reply.version(api: "1.2.3", firmware: "2.7.0", bootloader: "8.9.10", btStack: "11.12.13")
let battery = Data([13, 2, 98, 1])
let error = Data([0x2f, 2, 0x2f, 1])

precondition(InfoQuery.version.request.hexString == "0803000000")
precondition(InfoQuery.battery.request.hexString == "0c00")
precondition(InfoQuery.version.decode(version) == expected)
precondition(InfoQuery.version.decode(version.prefix(14) + Data(repeating: 0, count: 6)) == expected)
precondition(InfoQuery.battery.decode(battery) == .battery(level: 98, state: 1))
precondition(InfoQuery.battery.decode(Data([13, 2, 101, 1])) == .unexpected)
precondition(InfoQuery.battery.decode(Data([13, 1, 98, 1])) == .unexpected)
precondition(InfoQuery.battery.decode(version) == .unexpected)
precondition(InfoQuery.version.decode(battery) == .unexpected)
for (query, packet) in [(InfoQuery.version, version), (.battery, battery)] {
    precondition(query.decode(error) == .authenticationRequired)
    precondition(query.decode(Data([0x2f, 2, 0x2f, 2])) == .unexpected)
    for length in 0..<packet.count {
        precondition(query.decode(packet.prefix(length)) == .unexpected)
    }
    precondition(query.decode(packet + Data([0])) == .unexpected)
}
print("Info query tests passed")

let frame = "b20204760001"
precondition(ScanMode([]) == .bridge)
precondition(ScanMode(["--duration", "5"]) == .timed(5))
precondition(ScanMode(["--inspect", frame]) == .targeted(frame, .inspect))
precondition(ScanMode(["--info", frame.uppercased()]) == .targeted(frame, .info))
precondition(ScanMode(["--heart-rate", frame]) == .targeted(frame, .heartRate(60, wait: false, decode: false)))
precondition(ScanMode(["--heart-rate", frame, "420"])?.timeout == 510)
precondition(ScanMode(["--heart-rate", frame, "420", "--wait"]) == .targeted(frame, .heartRate(420, wait: true, decode: false)))
for args in [["--info", frame, "420", "--wait"], ["--info"], ["--info", "b202"], ["--info", "b2020476xx01"],
             ["--info", "4c0004760001"], ["--info", frame, "420"], ["--invalid", frame],
             ["--duration", "nan"], ["--duration", "-1"], ["--heart-rate", frame, "0"],
             ["--heart-rate", frame, "3601"], ["--heart-rate", frame, "NaN"]] {
    precondition(ScanMode(args) == nil)
}
print("Scanner CLI tests passed")

precondition(ScanMode(["--bpm", frame, "45", "--wait"]) == .targeted(frame, .heartRate(45, wait: true, decode: true)))
let simple = HeartMeasurement(Data([0, 73]), timestamp: 123)
precondition(simple?.bpm == 73 && simple?.timestamp == 123 && simple?.contact == nil && simple?.rrTicks == nil)
let full = HeartMeasurement(Data([31, 2, 1, 3, 2, 0, 4, 0, 3]), timestamp: 0)
precondition(full?.bpm == 258 && full?.contact == true && full?.energyKJ == 515 && full?.rrTicks == [1024, 768])
precondition(HeartMeasurement(Data([4, 0]), timestamp: 0)?.contact == false)
for bytes: [UInt8] in [[], [0], [1, 5], [8, 65, 0], [16, 65], [16, 65, 1], [0, 65, 0], [32, 65]] {
    precondition(HeartMeasurement(Data(bytes), timestamp: 0) == nil)
}
print("Heart measurement tests passed")
