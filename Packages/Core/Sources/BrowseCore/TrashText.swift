import TrashCore

/// `TrashCore`'un türlü nedenlerinin sözleri. Her `switch` eksiksizdir: yeni bir durum, sözü
/// yazılmadan derlenmez. İki dildeki karşılıklar testle aranır.
///
/// The words for the typed reasons of `TrashCore`. Every `switch` is exhaustive: a new case does
/// not compile without its words. A test looks for both languages.

extension BlockReason {
    public var phrase: Phrase {
        switch self {
        case .outsideAllowedLocations:
            Phrase("It is outside the places the app moves items from.")
        case .volumeRoot: Phrase("It is the top folder of a disk.")
        case .mountPoint: Phrase("Another volume is attached here.")
        case .firmlink: Phrase("It is a link of the system to another part of the disk.")
        case .otherSystemData: Phrase("It is data of the system.")
        case .scannedLocation: Phrase("It is the scanned location itself.")
        case .protectedFolder: Phrase("It is a protected folder of your home or of the system.")
        case .libraryFolder:
            Phrase("It is a main folder of the Library, which applications rely on.")
        case .keychains: Phrase("It holds your passwords and keys.")
        case .alreadyInTrash: Phrase("It is already in the Trash.")
        case .insidePackage:
            Phrase(
                "It is part of an application or a package. Move the whole application or package instead."
            )
        case .thisApplication: Phrase("It is this application.")
        case .syncRoot:
            Phrase("It is the top folder of a synced area, such as iCloud Drive or a cloud folder.")
        case .networkVolume: Phrase("It is on a network disk.")
        case .readOnlyVolume: Phrase("It is on a disk that cannot be written to.")
        case .unsupportedVolume:
            Phrase("Moving to the Trash is not supported on this kind of disk.")
        case .systemVolume: Phrase("It is on a volume of macOS or on a snapshot.")
        case .macOSInstallation:
            Phrase("This disk holds a macOS installation, so it can only be viewed.")
        case .externalSystemFolder: Phrase("It belongs to a system folder of this disk.")
        case .backup: Phrase("It is a backup, holds one, or is on a backup disk.")
        case .notOwned: Phrase("It belongs to another user.")
        case .systemProtected: Phrase("macOS protects it.")
        case .locked: Phrase("It is locked. Unlock it in Finder first.")
        case .linkedFolder: Phrase("It is a folder that has more than one path.")
        case .readByHelper:
            Phrase("It was found by the administrator scan, which only looks and changes nothing.")
        case .containsMountPoint(let path):
            Phrase("Another volume is attached inside it: %@", displayName(path))
        case .containsProtectedFolder(let path):
            Phrase("It holds a protected folder: %@", displayName(path))
        case .containsThisApplication: Phrase("It holds this application.")
        case .containsLinkedFolder(let path):
            Phrase("It holds a folder that has more than one path: %@", displayName(path))
        case .containsSyncRoot(let path):
            Phrase("It holds the top folder of a synced area: %@", displayName(path))
        case .containsItemsReadByHelper(let path):
            Phrase("It holds items found by the administrator scan: %@", displayName(path))
        case .notVerified(let failure): failure.phrase
        }
    }

    /// Yeniden tarama işe yarayabilir / A new scan can help
    var needsRescan: Bool {
        if case .notVerified(let failure) = self {
            return failure == .changedSinceScan || failure == .missing
        }
        return false
    }
}

extension InspectionFailure {
    public var phrase: Phrase {
        switch self {
        case .changedSinceScan:
            Phrase("This item changed after the scan. Scan again, then try once more.")
        case .missing: Phrase("It is no longer there. Scan again to update the list.")
        case .symbolicLinkInPath: Phrase("Its path now runs through a symbolic link.")
        case .permissionDenied: Phrase("It could not be checked: there is no permission.")
        case .pathTooLong: Phrase("Its path is too long to be checked.")
        case .unexpectedLocation: Phrase("It is not where it was expected to be.")
        case .accessEnded: Phrase("The app no longer has access to the scanned location.")
        case .downloadPolicyNotInEffect:
            Phrase("Downloads from iCloud could not be turned off, so nothing was looked at.")
        case .applicationNotFound:
            Phrase(
                "The app cannot find itself, so it cannot protect itself. Quit and open it again.")
        case .systemError(let code):
            Phrase("It could not be checked (system error %@).", String(code))
        }
    }
}

extension Concern.Kind {
    public var phrase: Phrase {
        switch self {
        case .synced:
            Phrase(
                "It, or something in it, is synced or may be: moving it can also remove it from your other devices and from people you share it with."
            )
        case .sharedWithOthers: Phrase("It, or something in it, is shared with other people.")
        case .photoLibrary: Phrase("It may hold all your photos and videos.")
        case .runningApplication: Phrase("An application in it is running.")
        case .backup: Phrase("It is a backup, or part of one.")
        case .hiddenHomeItem:
            Phrase("A hidden item of your home folder: it may hold settings, keys or passwords.")
        case .insideLibrary:
            Phrase("It is in the Library folder and may hold the data of an application.")
        case .installedTools:
            Phrase("It is part of installed command-line tools; programs may stop working.")
        case .unknownOwner: Phrase("This disk does not record who owns its files.")
        case .systemProtected: Phrase("It holds items that macOS protects.")
        case .locked: Phrase("It holds locked items.")
        case .unreadable:
            Phrase("Parts of it could not be read, so what is inside is not fully known.")
        }
    }
}

extension NotMovedReason {
    public var phrase: Phrase {
        switch self {
        case .blocked(let reason): reason.phrase
        case .needsConfirmation:
            Phrase("Something new was found after you confirmed, so it was not moved.")
        case .failed(let failure): failure.phrase
        case .stoppedEarlier: Phrase("Not moved: the work stopped after an earlier item.")
        }
    }
}

extension MoveFailure {
    public var phrase: Phrase {
        switch self {
        case .permissionDenied:
            Phrase("macOS did not allow it: there is no permission to move this item.")
        case .noTrashOnVolume: Phrase("This disk has no Trash.")
        case .readOnlyVolume: Phrase("The disk cannot be written to.")
        case .other(let domain, let code):
            Phrase("macOS could not move it (%@, %@).", domain, String(code))
        }
    }
}

extension PutBackObstacle {
    public var phrase: Phrase {
        switch self {
        case .mayBeSynced: Phrase("It was not put back because it may be synced.")
        case .oldPathOccupied:
            Phrase("It was not put back because something else is at its old place.")
        case .oldFolderChanged:
            Phrase("It was not put back because its old folder was replaced.")
        case .failed(let code):
            Phrase("It could not be put back (system error %@).", String(code))
        }
    }
}

extension TrashOutcome {
    /// Sonucun sözleri; sorunsuz taşınanda boş
    /// The words for the outcome; none for an item that was simply moved
    public var phrases: [Phrase] {
        switch self {
        case .moved: []
        case .movedWithEnclosingItem: [Phrase("Moved with the folder that held it.")]
        case .notMoved(let reason): [reason.phrase]
        case .otherItemPutBack:
            [
                Phrase(
                    "Another item took its place just before the move. That item was moved by mistake and has been put back."
                )
            ]
        case .otherItemInTrash(let url, let obstacle):
            [
                Phrase(
                    "Another item took its place just before the move and is now in the Trash: %@",
                    url.path(percentEncoded: false)),
                obstacle.phrase,
            ]
        case .uncertain(let lastKnown):
            [Phrase("The app cannot tell whether it was moved. Look in the Trash.")]
                + (lastKnown.map {
                    [Phrase("Last known place: %@", $0.path(percentEncoded: false))]
                } ?? [])
        }
    }
}

extension Phrase {
    /// İçindeki engelli öğe yüzünden yerinde bırakılan klasör
    /// A folder left in place because of a blocked item inside it
    static func leftForWhatItHolds(_ name: String) -> Phrase {
        Phrase("It is left in place because a selected item inside it cannot be moved: %@", name)
    }
}
