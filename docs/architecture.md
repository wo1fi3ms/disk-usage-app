# Architecture

A native macOS app (macOS 15 or later, universal binary, Swift 6 language mode) with no third-party dependencies.

## What exists today

| Part | Contents |
|---|---|
| `App/` | Thin SwiftUI app target: one window and the string catalog (English and Turkish). It does not scan yet |
| `Packages/Core`, `FileAccess` | Location selection with the system open panel, and the access lease |
| `Packages/Core`, `ScanCore` | Scan tree, read-only tree interface, single-threaded directory reader, size rules, the two passes over the start-up disk, volume figures, size formatting |
| `Packages/Core`, `VolumeInfo` | Mount table, used space and purgeable estimate of a volume |
| `Packages/Core/Tests` | Tests and the fixture generator (`TestSupport`, not part of any product) |
| `Config/App.xcconfig` | Product name, bundle identifier, version and deployment target |
| `scripts/` | Translation check and personal data check |

`App.xcodeproj` uses a file-system-synchronized folder for `App/`, so adding a file there does not change the project file.

## Access boundary

Everything that reads files (scan, freed space, volume measurement) takes an `AccessLease`, never a path or URL. `VolumeInfo` is below that line: it takes mount point paths and reads figures of mounted volumes, and lists no files. Outside the package a lease can only come from a `LocationAccess`, whose implementation today is the system open panel. A released lease is refused, also by a scan that is already running. The package has a `package`-level factory for tests.

## Scan tree

`ScanTree` is immutable and `Sendable`. It holds:

- one array of 56-byte nodes: allocated and logical size, parent, first child, child count, name offset and length, flags, volume index, inode and modification time;
- one UTF-8 name store, limited to 4 GB (a larger tree is an error);
- a volume table with the device numbers;
- the groups of hard links, and the mount points inside the scanned location that were not crossed.

The children of a folder are adjacent in the node array. Full paths are not stored; they are rebuilt from the parents.

Code outside the tree's construction reads it through `TreeReading` (children, parent, name, sizes, flags, identity, path), so that a later layer can wrap a tree and change what is seen.

A node's identity is its device, inode, modification time, kind (folder, file, symbolic link or other) and data length at scan time. A wrapper passes it on unchanged even where it changes sizes.

A folder whose extension is a package type on this Mac (`.app`, `.photoslibrary`) is flagged as a package; its contents are in the tree all the same. The bundle bit of the Finder info is not read.

Sizes:

- **Allocated** is the space on disk, all forks. A folder's total includes its own blocks, which are zero on APFS and HFS+ but not on exFAT and FAT.
- **Logical** is the length of the data fork (`st_size`) of everything that is not a folder.
- A file with several hard links is counted once. The link whose path sorts first (name by name, as bytes) has the size; the others show 0 and are flagged. The node keeps the real sizes, and the tree gives the links of a file in path order, so that a layer which removes the counted link can move the size to the next one.
- HFS+ can also hold hard links to folders. Such a folder is entered once, by the path that sorts first; the others are flagged and show 0. Unlike files they form no group, so the size cannot be passed on.
- Every APFS clone is counted at its full size and flagged "may share blocks".
- A file that is not on this Mac counts with its local allocated size; its logical size is its full length. It is flagged "not local".
- A node whose size, or the size of something below it, could not be read is flagged as a lower bound. Mount points do not count towards that; a folder that is not local does.
- Totals stop at the largest value instead of overflowing.

### Freed space

For a chosen item, a second read from disk gives the least space that removing it would free: the sum of the private sizes of its files, which leaves out blocks held by clones or snapshots. A file with several hard links counts only if all of them are inside the item. The private size covers the data fork only, so compressed files and resource forks are under-counted, and a file without data gives 0 without being read again. Where no private size is returned, a file counts in full only on HFS+, exFAT and FAT, which hold neither clones nor snapshots; elsewhere it counts as 0. The own blocks of folders are left out. A mount point, a folder that is not local, a folder that cannot be read, a folder counted elsewhere and a folder with hard links give 0, and what was counted through a firmlink is left out of a folder of the Data volume too.

## Directory reader

`TreeScanner` lists folders with `getattrlistbulk` on the calling thread.

- It does not start unless downloading of dataless (iCloud) files is turned off for the process (`DatalessPolicy`), and it never opens a file. `EDEADLK` and dataless items are marked as not local.
- Symbolic links are not followed. Mount points and automount triggers are not crossed, except for the Data volume of the start-up disk (below).
- Each folder is opened by name from its parent's descriptor, without following links, and checked to be the item seen in the listing. There is no recursion and no path is built, so trees deeper than `PATH_MAX` work. Only the deepest few folders stay open.
- A folder that cannot be read is marked in the tree (`EACCES` and `EPERM` separately) and the scan goes on, as are folders that can no longer be reached because the tree moved during the scan. Running out of memory or descriptors stops it.
- The scanned location is resolved to a path free of symbolic links once, before it is opened.
- Firmlinked folders are entered and take the identity of their target.
- Where the bulk call returns no allocated size (FAT), it is read per file.
- On a file system without `getattrlistbulk`, folders are listed with `readdir` and `fstatat` on the same descriptors, under the same rules.

### Start-up disk

The read-only System volume and the writable Data volume are joined by firmlinks. A scan of `/` reads them in two passes:

1. From `/`, entering firmlinked folders and remembering what they lead to. `/System/Volumes/Data` is a mount point and is not crossed.
2. After that has ended, the Data volume, below the same node. Folders already entered through a firmlink are not entered again; they stay in the tree with size 0. What is left is the data that no firmlink leads to, and the node is flagged so.

### Volume figures

When a whole volume is scanned, its used space (System and Data together on the start-up disk) is read before and after and compared with the allocated total of the tree:

| Used minus counted | Result |
|---|---|
| Zero or more | Unseen space; "at least" that much if files that may share blocks were counted |
| Negative, no larger than those files | Shared blocks explain the excess |
| Negative and larger | The numbers do not agree |

The result also carries the change during the scan, the purgeable estimate and the other mounted volumes of the same APFS container. Development builds apply a stricter bound when the count exceeds the used space: they read the clone ids and count each once. An excess that this does not explain is logged as a possible double count and reported as numbers that do not agree. Partly changed clones have ids of their own, so they can end up there too.

The recorded identity can differ from what `lstat` reports in two places:

- A mount point carries the identity of the folder it covers, not of the mounted volume. The Data node of the start-up disk is the exception, and so are mount points listed with the `readdir` fallback: they carry the identity of the mounted root.
- exFAT and FAT have no persistent ids, so there the inode of an empty file and the modification time of a folder can differ.

## Planned modules

Each is added to `Packages/Core` when it has real content.

| Module | Planned responsibility |
|---|---|
| `ScanCore` | Also: workers, progress and cancellation |
| `VolumeInfo` | Also: volume names and capacity for the start screen |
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
