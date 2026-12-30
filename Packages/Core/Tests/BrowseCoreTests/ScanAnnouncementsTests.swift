import Testing

@testable import BrowseCore

private func status(
    items: Int = 0, fraction: Double? = nil, isFinishing: Bool = false, title: String = "Made up"
) -> ScanStatus {
    ScanStatus(
        title: title, items: items, bytes: 0, folder: [], fraction: fraction,
        isFinishing: isFinishing)
}

@Test func aDiskScanIsToldAtTheStartAtEachQuarterAndAtTheEnd() {
    var announcements = ScanAnnouncements()
    let start = ContinuousClock.now
    func next(_ status: ScanStatus, _ second: Int) -> ScanAnnouncements.Message? {
        announcements.next(status, at: start + .seconds(second))
    }
    #expect(next(status(title: ""), 0) == nil)
    #expect(next(status(fraction: 0), 0) == .started(title: "Made up"))
    #expect(next(status(fraction: 0.3), 4) == nil)
    #expect(next(status(fraction: 0.3), 11) == .percent(25))
    #expect(next(status(fraction: 0.45), 40) == nil)
    // Atlanan çeyrek söylenmez, ulaşılan söylenir / A quarter passed over is skipped
    #expect(next(status(fraction: 0.8), 60) == .percent(75))
    #expect(next(status(fraction: 0.99), 90) == nil)
    #expect(next(status(fraction: 0.99, isFinishing: true), 91) == .finishing)
    #expect(next(status(fraction: 0.99, isFinishing: true), 120) == nil)
}

@Test func aFolderScanIsToldEveryHalfMinute() {
    var announcements = ScanAnnouncements()
    let start = ContinuousClock.now
    func next(_ items: Int, _ second: Int) -> ScanAnnouncements.Message? {
        announcements.next(status(items: items), at: start + .seconds(second))
    }
    #expect(next(0, 0) == .started(title: "Made up"))
    #expect(next(500, 10) == nil)
    #expect(next(900, 29) == nil)
    #expect(next(1_200, 31) == .found(items: 1_200))
    #expect(next(2_000, 45) == nil)
    #expect(next(3_000, 62) == .found(items: 3_000))
}

@Test func notReadAndPartlyReadHaveDifferentPatterns() {
    #expect(UnreadPattern([]) == nil)
    #expect(UnreadPattern([.partlyRead]) == .partlyRead)
    #expect(UnreadPattern([.permissionDenied]) == .notRead)
    #expect(UnreadPattern([.privacyDenied, .partlyRead]) == .notRead)
    #expect(UnreadPattern([.readFailed]) == .notRead)
    #expect(UnreadPattern([.mayShareBlocks]) == nil)
}
