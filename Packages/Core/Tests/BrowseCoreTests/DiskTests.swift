import Darwin
import Testing

@testable import VolumeInfo

@Test func onlyLocalVolumesTheSystemShowsAreListed() {
    let local = UInt32(MNT_LOCAL)
    #expect(Volumes.isListed(flags: local, fileSystem: "apfs"))
    #expect(Volumes.isListed(flags: local, fileSystem: "exfat"))
    // Ağ, gizli, aygıt ve otomatik bağlama birimleri / Network, hidden, device and automount
    #expect(!Volumes.isListed(flags: 0, fileSystem: "smbfs"))
    #expect(!Volumes.isListed(flags: local | UInt32(MNT_DONTBROWSE), fileSystem: "apfs"))
    #expect(!Volumes.isListed(flags: local, fileSystem: "devfs"))
    #expect(!Volumes.isListed(flags: local, fileSystem: "autofs"))
}

@Test func aDiskSaysWhyNothingCanBeMovedFromIt() {
    let readOnly = UInt32(MNT_RDONLY)
    #expect(Volumes.viewOnlyReason(flags: 0, fileSystem: "apfs", isStartupDisk: false) == nil)
    #expect(Volumes.viewOnlyReason(flags: 0, fileSystem: "hfs", isStartupDisk: false) == nil)
    #expect(
        Volumes.viewOnlyReason(flags: 0, fileSystem: "exfat", isStartupDisk: false)
            == .format("exFAT"))
    #expect(
        Volumes.viewOnlyReason(flags: readOnly, fileSystem: "hfs", isStartupDisk: false)
            == .readOnly)
    // Başlangıç diskinin kökü mühürlüdür / The root of the start-up disk is sealed
    #expect(Volumes.viewOnlyReason(flags: readOnly, fileSystem: "apfs", isStartupDisk: true) == nil)
}

@Test func theStartUpDiskIsListedFirstWithItsFigures() throws {
    let disks = Volumes.disks()
    let first = try #require(disks.first)

    #expect(first.isStartupDisk && first.mountPoint == "/")
    #expect(first.total > first.free)
    #expect(first.used == first.total - first.free)
    #expect(!first.name.isEmpty)
    #expect(disks.filter(\.isStartupDisk).count == 1)
}
