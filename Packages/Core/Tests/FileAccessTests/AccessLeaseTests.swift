import Foundation
import Testing

@testable import FileAccess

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
