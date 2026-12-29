# Architecture

A native macOS app (macOS 15 or later, universal binary, Swift 6 language mode) with no third-party dependencies.

## What exists today

| Part | Contents |
|---|---|
| `App/` | Thin SwiftUI app target: one window and the string catalog (English and Turkish). It does not scan yet |
| `Packages/Core`, `FileAccess` | Location selection with the system open panel, and the access lease |
| `Packages/Core`, `ScanCore` | Scan tree, read-only tree interface, single-threaded directory reader, size formatting |
| `Packages/Core/Tests` | Tests and the fixture generator (`TestSupport`, not part of any product) |
| `Config/App.xcconfig` | Product name, bundle identifier, version and deployment target |
| `scripts/` | Translation check and personal data check |

`App.xcodeproj` uses a file-system-synchronized folder for `App/`, so adding a file there does not change the project file.

## Access boundary

The scanner takes an `AccessLease`, never a path or URL. Outside the package a lease can only come from a `LocationAccess`, whose implementation today is the system open panel. A released lease is refused, also by a scan that is already running. The package has a `package`-level factory for tests.

## Scan tree

`ScanTree` is immutable and `Sendable`. It holds:

- one array of 56-byte nodes: allocated and logical size, parent, first child, child count, name offset and length, flags, volume index, inode and modification time;
- one UTF-8 name store, limited to 4 GB (a larger tree is an error);
- a volume table with the device numbers.

The children of a folder are adjacent in the node array. Full paths are not stored; they are rebuilt from the parents.

Code outside the tree's construction reads it through `TreeReading` (children, parent, name, sizes, flags, identity, path), so that a later layer can wrap a tree and change what is seen.

A node's identity is its device, inode, modification time, kind (folder, file, symbolic link or other) and data length at scan time. A wrapper passes it on unchanged even where it changes sizes.

Sizes:

- **Allocated** is the space on disk, all forks. A folder's total includes its own blocks, which are zero on APFS and HFS+ but not on exFAT and FAT.
- **Logical** is the length of the data fork (`st_size`) of everything that is not a folder.
- Every hard link and every APFS clone is counted at its full size for now.
- A node whose size, or the size of something below it, could not be read is flagged as a lower bound. Mount points do not count towards that.
- Totals stop at the largest value instead of overflowing.

## Directory reader

`TreeScanner` lists folders with `getattrlistbulk` on the calling thread.

- It does not start unless downloading of dataless (iCloud) files is turned off for the process (`DatalessPolicy`), and it never opens a file. `EDEADLK` and dataless items are marked as not local.
- Symbolic links are not followed. Mount points and automount triggers are not crossed.
- Each folder is opened by name from its parent's descriptor, without following links, and checked to be the item seen in the listing. There is no recursion and no path is built, so trees deeper than `PATH_MAX` work. Only the deepest few folders stay open.
- A folder that cannot be read is marked in the tree (`EACCES` and `EPERM` separately) and the scan goes on, as are folders that can no longer be reached because the tree moved during the scan. Running out of memory or descriptors stops it.
- The scanned location is resolved to a path free of symbolic links once, before it is opened.
- Firmlinked folders are entered and take the identity of their target.
- Where the bulk call returns no allocated size (FAT), it is read per file.
- A file system without `getattrlistbulk` gives an "unsupported" error.

The recorded identity can differ from what `lstat` reports in two places:

- A mount point carries the identity of the folder it covers, not of the mounted volume.
- exFAT and FAT have no persistent ids, so there the inode of an empty file and the modification time of a folder can differ.

## Planned modules

Each is added to `Packages/Core` when it has real content.

| Module | Planned responsibility |
|---|---|
| `ScanCore` | Also: workers, progress and cancellation, hard link, clone, cloud and volume rules |
| `VolumeInfo` | Volume capacity, mount points, firmlinks |
| `RingLayout` | Half ring arc layout and hit testing, as pure functions |
| `TrashCore` | Protection policy, verification, Trash service, overlay for moved items |
| `FileAccess` | Also: permission guidance |

The screens and the half ring view will live in the app target.

## Rules

These hold for all code, existing and planned.

- **Local only.** Files are read on this Mac and nothing about them leaves it. Network volumes are not scanned in the first release.
- **Trash only.** The app will only ever move items to the Trash, after confirmation. It will not delete permanently, and protected locations will be blocked.
- **No network.** No connections, no telemetry, no built-in updater.
- **No signing secrets in the repository or on GitHub.** Builds here are signed ad hoc; release signing happens on the owner's machine.
- **Two languages.** User-facing text exists in English and Turkish. The build checks enforce this for localizable strings in the app target only.
