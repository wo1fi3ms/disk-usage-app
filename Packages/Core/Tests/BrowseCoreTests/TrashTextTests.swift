import Foundation
import Testing
import TrashCore

@testable import BrowseCore

/// Her durum bir kez; yeni bir durum eklenince `switch` derlenmez
/// Every case once; adding a case stops the `switch` from compiling
private let failures: [InspectionFailure] = [
    .changedSinceScan, .missing, .symbolicLinkInPath, .permissionDenied, .pathTooLong,
    .unexpectedLocation, .accessEnded, .downloadPolicyNotInEffect, .applicationNotFound,
    .systemError(code: 1),
]

private func isListed(_ failure: InspectionFailure) -> Bool {
    switch failure {
    case .changedSinceScan, .missing, .symbolicLinkInPath, .permissionDenied, .pathTooLong,
        .unexpectedLocation, .accessEnded, .downloadPolicyNotInEffect, .applicationNotFound,
        .systemError:
        failures.contains(failure)
    }
}

private let blockReasons: [BlockReason] = [
    .outsideAllowedLocations, .volumeRoot, .mountPoint, .firmlink, .otherSystemData,
    .scannedLocation, .protectedFolder, .libraryFolder, .keychains, .alreadyInTrash,
    .insidePackage, .thisApplication, .syncRoot, .networkVolume, .readOnlyVolume,
    .unsupportedVolume, .systemVolume, .macOSInstallation, .externalSystemFolder, .backup,
    .notOwned, .systemProtected, .locked, .linkedFolder, .containsMountPoint("a"),
    .containsProtectedFolder("a"), .containsThisApplication, .containsLinkedFolder("a"),
    .containsSyncRoot("a"), .readByHelper, .containsItemsReadByHelper("a"),
]

private func isListed(_ reason: BlockReason) -> Bool {
    switch reason {
    case .outsideAllowedLocations, .volumeRoot, .mountPoint, .firmlink, .otherSystemData,
        .scannedLocation, .protectedFolder, .libraryFolder, .keychains, .alreadyInTrash,
        .insidePackage, .thisApplication, .syncRoot, .networkVolume, .readOnlyVolume,
        .unsupportedVolume, .systemVolume, .macOSInstallation, .externalSystemFolder, .backup,
        .notOwned, .systemProtected, .locked, .linkedFolder, .containsMountPoint,
        .containsProtectedFolder, .containsThisApplication, .containsLinkedFolder,
        .containsSyncRoot, .readByHelper, .containsItemsReadByHelper:
        blockReasons.contains(reason)
    case .notVerified(let failure):
        failures.contains(failure)
    }
}

private let moveFailures: [MoveFailure] = [
    .permissionDenied, .noTrashOnVolume, .readOnlyVolume, .other(domain: "d", code: 1),
]

private func isListed(_ failure: MoveFailure) -> Bool {
    switch failure {
    case .permissionDenied, .noTrashOnVolume, .readOnlyVolume, .other:
        moveFailures.contains(failure)
    }
}

private let obstacles: [PutBackObstacle] = [
    .mayBeSynced, .oldPathOccupied, .oldFolderChanged, .failed(code: 1),
]

private func isListed(_ obstacle: PutBackObstacle) -> Bool {
    switch obstacle {
    case .mayBeSynced, .oldPathOccupied, .oldFolderChanged, .failed: obstacles.contains(obstacle)
    }
}

private let notMovedReasons: [NotMovedReason] =
    blockReasons.map { .blocked($0) } + moveFailures.map { .failed($0) }
    + [.needsConfirmation([]), .stoppedEarlier]

private let outcomes: [TrashOutcome] =
    notMovedReasons.map { .notMoved($0) }
    + obstacles.map { .otherItemInTrash(at: URL(filePath: "/made-up"), $0) }
    + [
        .movedWithEnclosingItem, .otherItemPutBack, .uncertain(lastKnown: nil),
        .uncertain(lastKnown: URL(filePath: "/made-up")),
    ]

private let refusals: [TrashRefusal] = [
    .scannedLocation, .groupRow, .mountPoint, .otherSystemData, .viewOnlyFormat("exFAT"),
    .readOnlyDisk, .unreadListShown,
]

@Test func everyReasonForNotMovingIsSaidInBothLanguages() throws {
    let catalog = try Catalog.app()
    #expect(blockReasons.allSatisfy(isListed))
    #expect(failures.allSatisfy(isListed))
    #expect(moveFailures.allSatisfy(isListed))
    #expect(obstacles.allSatisfy(isListed))
    let phrases =
        blockReasons.map(\.phrase) + failures.map(\.phrase) + moveFailures.map(\.phrase)
        + obstacles.map(\.phrase) + notMovedReasons.map(\.phrase)
        + Concern.Kind.allCases.map(\.phrase) + outcomes.flatMap(\.phrases)
        + refusals.compactMap(\.phrase) + [.leftForWhatItHolds("a")]
    #expect(Concern.Kind.allCases.count == 12)
    for phrase in phrases {
        #expect(catalog.text(phrase.key, "en") != nil, "\(phrase.key)")
        let turkish = catalog.text(phrase.key, "tr")
        #expect(turkish != nil && turkish != phrase.key, "\(phrase.key)")
        // Sözlerin sayısı yer tutuculara eşittir / As many words as there are placeholders
        for text in [phrase.key, turkish ?? ""] {
            #expect(text.matches(of: /%(\d\$)?@/).count == phrase.arguments.count, "\(text)")
        }
    }
    // Yazılmayan nedenler bilerek boştur / The reasons not written are empty on purpose
    #expect(TrashRefusal.busy.phrase == nil)
    #expect(TrashRefusal.notAvailable.phrase == nil)
}
