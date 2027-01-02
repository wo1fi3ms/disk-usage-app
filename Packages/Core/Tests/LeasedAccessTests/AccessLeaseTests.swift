import Foundation
import Synchronization
import Testing

@testable import LeasedAccess

@Test func leaseGivesItsLocationUntilReleased() throws {
    let url = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
    let lease = AccessLease.forTesting(directory: url)

    #expect(!lease.isReleased)
    #expect(try lease.location() == url)

    lease.release()
    lease.release()

    #expect(lease.isReleased)
    #expect(throws: AccessLeaseError.released) {
        try lease.location()
    }
}

@Test func theAccessEndsWhenTheLastHolderLetsGoOfAReleasedLease() throws {
    let ends = Atomic<Int>(0)
    let lease = AccessLease.forTesting(directory: URL(filePath: "/tmp")) {
        ends.wrappingAdd(1, ordering: .relaxed)
    }
    var first: AccessHold? = try lease.hold()
    var second: AccessHold? = try lease.hold()
    first = nil
    #expect(ends.load(ordering: .relaxed) == 0)

    lease.release()

    #expect(throws: AccessLeaseError.released) { try lease.hold() }
    #expect(!lease.hasEnded)
    second = nil
    #expect(lease.hasEnded)
    lease.release()
    #expect(ends.load(ordering: .relaxed) == 1)
    _ = (first, second)
}

@Test func releasingAnUnheldLeaseEndsTheAccessAtOnce() {
    let lease = AccessLease.forTesting(directory: URL(filePath: "/tmp"))

    lease.release()

    #expect(lease.hasEnded)
}
