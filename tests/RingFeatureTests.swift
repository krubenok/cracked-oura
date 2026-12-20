
var report = RingFeatureReport()
for (id, _) in RingFeatureReport.features {
    precondition(report.next == Data([0x2f, 2, 0x20, id]))
    precondition(!report.receive([0x2f, 2, 0x2f, 1]))
    precondition(!report.receive([0x2f, 6, 0x21, 255, 1, 0, 0, 0]))
    precondition(report.receive([0x2f, 6, 0x21, id, id == 4 ? 0 : 1, 0, 0, 0]))
}
precondition(report.next == nil)
precondition(report.lines[0].contains("Off"))
precondition(report.lines[1].contains("Automatic"))
precondition(!report.receive([]))
print("Read-only feature reporting tests passed")
