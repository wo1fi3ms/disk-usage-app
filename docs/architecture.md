# Architecture

A native macOS app (macOS 15 or later, universal binary, Swift 6 language mode) with no third-party dependencies.

## What exists today

| Part | Contents |
|---|---|
| `App/` | The app: start, scanning, result and error screens, the outline list, the detail panel with its two charts, the access guide, the list of unread folders, the sheet of a move to the Trash, the Settings window and the string catalog (English and Turkish) |
| `Helper/` | The helper program of the administrator scan: one line that starts `AdminScanHelper`. It is inside the app bundle. Direct channel only |
| `Packages/Core`, `BrowseCore` | What the screens show and do, without views: session and scan state, the list's rows and selection, the flow of a move to the Trash, the elements of the charts, the width of the panel, error and item states, colour tones, the choice of language |
| `Packages/Core`, `LeasedAccess` | The access lease: the one thing that lets code read a location. Links no window framework |
| `Packages/Core`, `FileAccess` | Location selection (system open panel, a dropped folder, a listed disk), which gives a lease |
| `Packages/Core`, `ScanCore` | Scan tree, read-only tree interface, directory reader and worker pool, progress and cancellation, size rules, the two passes over the start-up disk, volume figures, size formatting |
| `Packages/Core`, `VolumeInfo` | Mount table, the local disks of the start screen, size, used and free space and purgeable estimate of a volume |
| `Packages/Core`, `ChartLayout` | Grouping rule, node and half ring layouts, hit testing. No drawing |
| `Packages/Core`, `TrashCore` | Trash policy, checks before and after a move, Trash service, overlay for moved items |
| `Packages/Core`, `AdminScan` | The messages of the administrator scan, used by both ends: format, request and its parser, checks on the answer. No screen uses it yet |
| `Packages/Core`, `AdminScanClient` | The app's end of the connection to the helper, and the registration of the helper. No screen uses it yet |
| `Packages/Core`, `AdminScanLink` | What both ends agree on: the calls, the form of the proof, the names and how a signature is checked. Opens no files, asks for no rights |
| `Packages/Core`, `AdminScanHelper` | The helper's half of the administrator scan: the listener, the confirmation, checks on the request, opening and reading the folders |
| `Packages/Core`, `UpdateCheck` | The check for a new version: the one request, reading its answer, consent and the daily limit. The only part that uses the network. Direct channel only |
| `Packages/Core`, `scan-bench`, `admin-scan-bench` | Local command-line tools that time a scan and the parts of an administrator scan. Not part of the app, not shipped |
| `Packages/Core/Tests` | Tests and the fixture generator (`TestSupport`, not part of any product) |
| `Config/App.xcconfig` | Product name, release slug, repository owner, bundle identifier, version, deployment target and the switch of the administrator scan; `Config/Info.plist` adds the repository to the generated property list |
| `scripts/` | Translation check, personal data check, checks of the bundle and of privileged calls, the screen rendering tool and the release scripts ([releasing.md](releasing.md)) |

`App.xcodeproj` uses a file-system-synchronized folder for `App/`, so adding a file there does not change the project file.

## Access boundary

Everything that reads files (scan, freed space, volume measurement) takes an `AccessLease`, never a path or URL. `VolumeInfo` is below that line: it takes mount point paths and reads figures of mounted volumes, and lists no files. Outside the package a lease can only come from a `LocationAccess`: the system open panel, or an item dropped on the window. A third one, for the scan button of a listed disk, can only be made inside the package. The boundary stops accidental use, not a determined caller: the way that takes a dropped item also gives a lease to code that puts a URL into an item provider. A released lease is refused, also by a scan that is already running. Every scan worker holds the lease: after a release the access itself ends only when the last holder has left, so it is not withdrawn under a worker that is inside a system call (in the direct build there is nothing to withdraw). The package has a `package`-level factory, used by the tests and by the benchmark tools.

One reading has no lease: `FolderReading` reads a folder that its caller has already opened. It is meant for the helper of the administrator scan, is `package`-level, and takes an open descriptor instead of a path. What the app links of the administrator scan (`AdminScan`, `AdminScanClient`, `AdminScanLink`) opens no files of the user; it reads its own bundle to recognise the registered helper; the code that opens folders by path is in a product of its own (`AdminScanHelper`), which the app must not link.

## Scan tree

`ScanTree` is immutable and `Sendable`. It holds:

- one array of 56-byte nodes: allocated and logical size, parent, first child, child count, name offset and length, flags, volume index, inode and modification time;
- one UTF-8 name store, limited to 4 GB (a larger tree is an error);
- a volume table with the device numbers;
- the groups of names whose size counts once (hard links and pure copies), in flat arrays, and the mount points inside the scanned location that were not crossed;
- two volume UUIDs, read from open folders during the scan: that of the scanned location, and that of the volume firmlinks lead to. The System and Data volumes of the start-up disk share a device number, so the volume table cannot tell them apart. A volume without a UUID has none here either.

The children of a folder are adjacent in the node array. Full paths are not stored; they are rebuilt from the parents.

Code outside the tree's construction reads it through `TreeReading` (children, parent, name, sizes, flags, identity, volume UUID, path), so that a later layer can wrap a tree and change what is seen.

A node's identity is its device, inode, modification time, kind (folder, file, symbolic link or other) and data length at scan time. A wrapper passes it on unchanged even where it changes sizes.

A folder whose extension is a package type on this Mac (`.app`, `.photoslibrary`) is flagged as a package; its contents are in the tree all the same. The bundle bit of the Finder info is not read.

Sizes:

- **Allocated** is the space on disk, all forks. A folder's total includes its own blocks, which are zero on APFS and HFS+ but not on exFAT and FAT.
- **Logical** is the length of the data fork (`st_size`) of everything that is not a folder.
- A file with several hard links is counted once. The link whose path sorts first (name by name, as bytes) has the size; the others show 0 and are flagged. The node keeps the real sizes and the tree keeps the names that share one count together, so that a layer which removes the counted one can move the size to the next in path order.
- HFS+ can also hold hard links to folders. The contents of such a folder are listed once and put under the path that sorts first among those that can be opened; the others are flagged and show 0. Unlike files they form no group, so the size cannot be passed on.
- APFS clones that are pure copies (files of one volume with the same clone id and the same allocated size) are counted once, at the path that sorts first; the others show 0 and are flagged as copies counted elsewhere. Only copies the scan saw count: in a scan of one folder, a copy outside it does not matter. A file with hard links is first handled as a hard link and then takes part as one file. A copy that was partly changed has a clone id of its own: it counts in full and is flagged "may share blocks", as is the counted copy, so where such files exist the totals are an upper bound. The same holds for a copy whose resource fork was written afterwards: it keeps the id but not the size. Copies with the same id and size whose resource forks differ only in content are not told apart. File systems without clones, and files that do not report that they may share blocks, count as before.
- Clone ids are read with the listing and kept only for files that may share blocks and take space, in a table apart from the nodes (12 bytes each). Grouping them needs one sort. The table stays with the tree, so that copies can be grouped again when the result of another reading is added.
- A file that is not on this Mac counts with its local allocated size; its logical size is its full length. It is flagged "not local".
- A node whose size, or the size of something below it, could not be read is flagged as a lower bound. Mount points do not count towards that; a folder that is not local does.
- Totals stop at the largest value instead of overflowing.

### Freed space

For a chosen item, a second read from disk gives the least space that removing it would free: the sum of the private sizes of its files, which leaves out blocks held by clones or snapshots. A file with several hard links counts only if all of them are inside the item. The private size covers the data fork only, so compressed files and resource forks are under-counted, and a file without data gives 0 without being read again. Where no private size is returned, a file counts in full only on HFS+, exFAT and FAT, which hold neither clones nor snapshots; elsewhere it counts as 0. The own blocks of folders are left out. A mount point, a folder that is not local, a folder that cannot be read, a folder counted elsewhere and a folder with hard links give 0, and what was counted through a firmlink is left out of a folder of the Data volume too.

## Directory reader

`TreeScanner` lists folders with `getattrlistbulk` on the workers described below.

- It does not start unless downloading of dataless (iCloud) files is turned off for the process (`DatalessPolicy`), and it never opens a file. `EDEADLK` and dataless items are marked as not local.
- Symbolic links are not followed. Mount points and automount triggers are not crossed, except for the Data volume of the start-up disk (below).
- Each folder is opened by name from its parent's descriptor, without following links, and checked to be the item seen in the listing. There is no recursion and no path is used to open anything, so trees deeper than `PATH_MAX` work. Each worker keeps only its deepest few folders open.
- A folder that cannot be read is marked in the tree (`EACCES` and `EPERM` separately) and the scan goes on, as are folders that can no longer be reached because the tree moved during the scan. Running out of memory or descriptors stops it.
- The scanned location is resolved to a path free of symbolic links once, before it is opened.
- Firmlinked folders are entered and take the identity of their target.
- Where the bulk call returns no allocated size (FAT), it is read per file.
- On a file system without `getattrlistbulk`, folders are listed with `readdir` and `fstatat` on the same descriptors, under the same rules.

### Workers

A scan uses at most 8 workers on threads of its own, not on Swift's shared pool. Every call into the file system, including resolving and opening the location, is made by a worker.

- A worker walks depth first. When another worker has nothing to do, it hands over subfolders from the top of its walk, each with a duplicate of the parent's descriptor.
- The folder queue (`FolderQueue`, built on `NSCondition`) is the meeting point: waiting jobs, finished fragments, claimed linked folders and whether the scan is still running. A worker writes only to node and name stores of its own.
- Each job produces a fragment. When all folders are read, the last worker to leave joins the fragments (a cancel stops this too), laying the nodes out level by level. The content of the tree does not depend on the number of workers or on the order in which folders were read.
- Every worker checks the no-download policy before it reads.

### Progress and cancellation

`TreeScanner.start` returns a `Scan` at once: a number, a stream of `ScanProgress` values, `tree()` to await the result and `cancel()`. `TreeScanner.scan` is the same scan for a caller that wants to block.

- Progress carries the scan number, the items and allocated bytes found, one of the folders being read, whether the results are being merged and, for a whole volume, the used space before the scan. Pure copies are counted once in the found bytes too. An approximate percentage is the found bytes over that space; a folder scan has none. At most 10 values a second are published and only the newest is kept.
- `cancel()` waits for nothing: unless the scan had already finished, the result is `.cancelled` when it returns. Workers look at the flag at every folder and every batch. A worker inside a system call frees its memory and leaves when the call returns; whatever it brings is discarded.
- Workers of cancelled or failed scans that have not left count as stuck. With more than 16 of them a new scan is refused (`.tooManyStuckWorkers`).

### Benchmark

`scan-bench <path> [--workers 1...8] [--runs N] [--progress]` prints the median and range of the scan time, the item count, the totals, peak memory and the load. With `--progress` it scans as the app does, counting progress. It refuses the start-up disk and the home folder unless `--allow-home-and-root` is given.

```bash
swift run -c release --package-path Packages/Core scan-bench /Applications
```

### Start-up disk

The read-only System volume and the writable Data volume are joined by firmlinks. A scan of `/` reads them in two passes:

1. From `/`, entering firmlinked folders and remembering what they lead to. `/System/Volumes/Data` is a mount point and is not crossed.
2. After that has ended altogether, the Data volume, below the same node. Folders already entered through a firmlink are not entered again; they stay in the tree with size 0. What is left is the data that no firmlink leads to, and the node is flagged so.

### Volume figures

When a whole volume is scanned, its used space (System and Data together on the start-up disk) is read before and after and compared with the allocated total of the tree:

| Used minus counted | Result |
|---|---|
| Zero or more | Unseen space; "at least" that much if files that may share blocks were counted |
| Negative, no larger than those files | Shared blocks explain the excess |
| Negative and larger | The numbers do not agree |

The result also carries the change during the scan, the purgeable estimate, the other mounted volumes of the same APFS container and the size and free space of the disk. Pure copies are already counted once in the tree, so an excess can only come from partly changed clones, from changes during the scan or from a fault.

**What the disk holds** is its size minus its free space, the figure of the start card. On APFS that is the whole container, so it is split into three parts that add up to it: what the scan found, what it did not see (the outcomes above) and the rest, which is the volumes that were not measured (Preboot, Recovery, VM) and the structures of the disk. The two are read one right after the other, and the measured volumes are never taken to be larger than what the disk holds, so the parts add up also if the disk changed during the scan. If the size of the disk cannot be read, the used space of the measured volumes stands in and there is no percentage. A percentage is rounded down: 100 % means that nothing is free.

The recorded identity can differ from what `lstat` reports in two places:

- A mount point carries the identity of the folder it covers, not of the mounted volume. The Data node of the start-up disk is the exception, and so are mount points listed with the `readdir` fallback: they carry the identity of the mounted root.
- exFAT and FAT have no persistent ids, so there the inode of an empty file and the modification time of a folder can differ.

## Chart layout

`ChartLayout` is pure code over `TreeReading`: the same content gives the same result. It uses allocated sizes, returns roles (never colours) and uses coordinates with the origin at the top left.

**Grouping** (`FolderGrouping`), shared by the list and both charts:

- With 20 items or fewer, all are separate.
- With more, an item is separate if it is at least 1 % of the folder and at least 1,000,000 bytes; at most 20. If fewer than 5 pass, the 5 largest are separate anyway.
- The rest is one group with a count, a size and its largest item. A group never holds a single item.
- Items are ordered by size, then by name (UTF-8 bytes). Each "page" adds up to 100 items from the group, up to 2,000 (2,001 when a single item would be left over).
- The largest items are picked with a bounded heap, without sorting all children.
- The total is the sum of the children. A folder's own blocks (exFAT, FAT) are not part of it.

**Node view** (`NodeLayout`): the folder in the centre, its 6 largest separate items and a group node around it, and around each of those items its 2 largest items. With exactly one item more than 6, that seventh item takes the group node's place, without inner items. Every node has a fixed slot, so circles and labels cannot overlap; the smallest panel is 352 x 390 points and the slots grow with the panel. Item areas are proportional to size, with a minimum radius. The centre has a fixed radius, so it is out of proportion when the largest item fills its slot. Text measuring, size formatting, the group's long and short name and, if wanted, another name for a node are passed in; the module assumes a line height of about 15 points. A text carrying a number is never shortened: a group's name falls back to its short form, and a text that still does not fit stays empty. Links may pass under labels, so the view draws them first. The centre shows the folder's own total, which on exFAT and FAT is a little more than the sum of its items. A circle with a radius of 20 points or more that the size fits in carries it inside; otherwise the size is below the name.

**Size marks** (`SizeMark`): a size is exact, a minimum ("at least") or unknown ("—"), by the same rule as in the list; a group is a minimum if an item in it is. The formatter gets the mark and returns the forms of the text, longest first.

**Half ring** (`HalfRingLayout`): up to 6 rings over 180 degrees, the grouping rule in every folder. Arcs under 1 degree join the group arc, unless only one item with a size above 0 would be in it; items of size 0 have no arc. An item drawn alone under 1 degree gets no arcs outside it. A ring that would take the total past 1,499 arcs is left out, with all rings outside it. A folder of very small items may have no arc marked as largest.

Both layouts can be resized without reading the tree again; a chart does so when only its size changes.

**Hit testing** returns an item, or a group with its folder, count, size and largest item. It finds nodes by distance to the circles (with an optional margin for small ones); arcs by polar coordinates and a binary search in the ring.

## Moving to the Trash

`TrashCore` moves scanned items to the Trash with `FileManager.trashItem`. There is no permanent delete, not even when a move fails. `TrashService` has two steps: `review` looks at the chosen nodes and moves nothing; `move` takes only items that came out of a review and were confirmed, checks everything again and handles them one by one. Results are typed reasons, not text. Both steps read the disk on the calling thread.

**Policy** (`TrashPolicy`): a pure function with three outcomes: allowed, extra confirmation with reasons, blocked. It is an allow list, relative to the root of the item's volume; what is not on it is blocked, and blocks come first.

| Place | Outcome |
|---|---|
| Inside the user's home folder, `/Applications`, `/Users/Shared` | Allowed |
| Second level and below in `~/Library`; dot items at the home root and what is in them; inside `/opt/homebrew` and `/usr/local`; photo libraries; backups on the start-up disk | Extra confirmation |
| Inside a local external volume without macOS, if the user owns the item | Allowed; extra confirmation if the volume ignores ownership |

Blocked even there: those places and the standard home folders themselves, direct children of `~/Library`, the root of a synced area (see below), keychains, volume roots, mount points, firmlinks, the inside of packages, what is in the Trash, this app, items the system protects or that are locked, folders with several hard links, what the [administrator scan](#administrator-scan) read and every folder that holds such items, and the scanned location itself. On external volumes also `Library`, `System`, `Users` and all dot items at the root, and backups with the folders that hold them. Volumes that are read-only, not local, or not APFS or HFS+ with persistent ids and a UUID are view only, as is an external volume with macOS on it or with a Time Machine backup in the APFS layout.

The path is read back from the open descriptor of the parent folder. To be blocked, a match by name (ignoring case, Unicode form and invisible characters) or by device and inode is enough; to be allowed, the path must match byte for byte and the folder by its identity too. This app is known by its identity at launch, by its path, and, when macOS runs it from a randomized read-only location, by its inode alone; if it was not found at launch, nothing is moved.

**Subtree.** The folder is read again from disk. A mount point, a protected folder, this app, the root of a synced area or a folder with several hard links inside blocks the move. Running applications, protected or locked items, backups, photo libraries, synced items and parts that cannot be read ask for extra confirmation, with a count and the first examples. Synced items are found by the attributes of the item, the folders above it and those below; a question the system answers with an error counts as synced.

**Synced areas.** The root of a synced area is blocked, and so is a folder that holds one: the item marked as a sync root by the system (`EF_IS_SYNC_ROOT`), and `~/Library/CloudStorage` (third-party cloud folders) and `~/Library/Mobile Documents` (iCloud Drive and the folders of apps) with each of their direct children, also when they are links to another place. What is inside a synced area needs extra confirmation; inside those two folders the warning is always added.

**Identity.** Just before the move the parent is opened without following any symbolic link, and the parent and the item must be the ones the scan saw (device, inode, kind; size and modification time for everything but folders). The volume must have the UUID it had in the scan; a disk that was replaced by another one is refused in the review already. A finding that was not confirmed stops that item, even if the number is the same. Once the subtree is read, everything outside it is asked for again and the policy is applied once more; what changes inside the folder after it was read is not noticed. `trashItem` works by path, so a short window remains. That is why the item at the returned location is compared as well, or, if the Trash cannot be read, the path of a descriptor that follows the item:

- If another item was moved, the remaining work stops. It is put back with `RENAME_EXCL`, which never replaces anything, and checked again.
- It stays in the Trash, and its location is reported, if the old path is taken, if another folder is there now, or if the item is synced or the system cannot say.
- If the result cannot be verified, the work stops and the last known location is reported.

**Access.** `review` and `move` hold the lease while they work. If it is released during a move, the item under way is finished, the rest is not moved, and only then does the access end.

**Overlay** (`TreeOverlay`): wraps a `ScanTree` and implements `TreeReading` without the moved items. Totals and lower-bound marks of the folders above are worked out again, and the size of a removed counted hard link or copy passes to the first link or copy that remains in path order, so the result equals a new scan that does not cover the Trash.

Tests make real moves only inside disk images they mount themselves, after checking that the Trash of the image is inside the image. Everything else uses a stand-in. No step of a test image can ask for a password: images are made and attached unmounted with `hdiutil`, mounted with `/sbin/mount` and let go with `umount` and `hdiutil detach`, one at a time, and `diskutil` is not used. ExFAT cannot be mounted that way unless its kernel extension is already loaded, so its cases are left out otherwise.

## Administrator scan

An optional, read-only second reading of the folders that file permissions closed to the user's own scan (`EACCES`), by a helper process with administrator rights. **No screen uses it yet**, so the app neither registers nor calls the helper. The tests run both ends over anonymous connections, with stand-ins for the signature, the confirmation and the registration; what only a copy signed with a Developer ID can show is listed below.

The parts:

- `AdminScan` (both sides): the message format, `AdminScanRequest` and the parser of it, `AdminScanAnswer`.
- `AdminScanClient` (app side): `HelperClient`, which runs one scan over a connection of its own, and `HelperRegistration`.
- `AdminScanHelper` (helper side): `HelperProcess`, the whole program; `HelperListener`, its XPC end; `ConfirmationCheck`, the question to the administrator; `HelperService`, one per process, and a `HelperConnection` for each connection. What it offers is the version, start and cancel; `invalidate()` is called when the connection is lost.
- `AdminScanLink` (both sides): the two XPC interfaces, the proof, `HelperNames` and `SignedIdentity`.
- `ScanCore`: `FolderReading`, `closedFolders`, `FolderReadings` (what another reading found, checked item by item) and `ScanTree.adding` (the merge). It knows nothing about rights or messages.

A build for the App Store says `ADMIN_SCAN = NO` in `Config/App.xcconfig`. Then the bundle holds neither the helper nor its launchd list, the app links none of the `AdminScan…` products above, and code under `#if ADMIN_SCAN` is not compiled. `make store-check` builds such an app and checks that; it is not part of `make check`.

### The helper program

The helper is a target of the Xcode project, `Contents/MacOS/<name>Helper`, with its launchd list in `Contents/Library/LaunchDaemons`. The list is written from the build settings. Product name and bundle identifier in `Config/App.xcconfig` are the only source: launchd label, Mach service, signing identifier and the name of the list are the bundle identifier with `.helper`. At run time the code takes the identifier from its own signature. `check_bundle.py` and the tests fail if one of them differs.

launchd starts the helper when the app connects. There is no `RunAtLoad` and no `KeepAlive`. The process ends after 15 seconds without a running scan; an open connection does not keep it, nor does a cancelled scan that hangs in a system call. launchd starts a job at most once in 10 seconds (`launchd.plist(5)`, `ThrottleInterval`), so a scan right after the helper ended can begin late.

`main` is one call, so that all the logic can be tested in the package. The helper links no window framework and no code that registers; the bundle check looks at the libraries it links.

### The connection

Both ends check the signature of the other before any message counts: the listener with `setConnectionCodeSigningRequirement`, the app with `setCodeSigningRequirement`. The requirement names Apple's anchor, the two marks of a Developer ID certificate, the team and the exact identifier of the other program. The team is not written down anywhere. Each side reads it from its own signature and then has the system confirm that its running code is valid and meets a requirement with that very team (`SecCodeCheckValidity`). **A copy without a Developer ID signature**, such as every build made from this repository, has no identity in this sense: its helper exits before it listens, and the app says that the scan is not available.

The interface is `version`, `start` and `cancel`, and one call back to the app, `receive`, answered when a chunk has been dealt with. `Data` is the only class allowed. Sizes are checked before anything is decoded.

The app opens a connection for each scan, asks the helper for a sign of life every 15 seconds and gives up when such a question has stayed unanswered for 45 seconds (noticed at the next of these steps); a quiet scan that is alive is waited for. If the connection is interrupted or lost, the scan ends on both sides and is not resumed. The helper ends the connection when the app no longer acknowledges chunks.

One wait has no limit of its own: a file system that does not answer while the helper reads a folder. Reading a large folder is silent for long, too, and the two cannot be told apart. The scan then lasts until it is cancelled or the app quits, both of which work at once; until then other users of the Mac are told that the helper is busy.

The requirement does not name a version. Every release signed with the same team and identifier is accepted by the other end, also an old one. If a release has a hole that matters here, the version of the message format has to be raised with the fix, so that both ends refuse the old one.

### The confirmation

The helper, not the app, asks an administrator, once for every scan and after the request has arrived. The app only sends the external form of an empty authorization object, which lets the dialog appear in the session of the user, and the language. The form carries no right, so a stolen or repeated one does not give a scan. Whoever holds it can raise a dialog of their own on the object, and a right gained that way makes the helper refuse the scan in step 2. In this order the helper:

1. reads the rule of the right `system.privilege.admin` (`kAuthorizationRightExecute`) and refuses unless it makes a member of the group `admin` authenticate, does not share confirmations with other programs and does not accept the owner of the session instead;
2. asks for the right without allowing interaction. Only the answer "interaction not allowed" leads on: then someone has to be asked. If the right is given, there is an old confirmation or a rule that asks nobody; then, and after any other error, the scan is refused;
3. asks with interaction. The answer is the return value of this one call and is kept nowhere, so it belongs to the request at hand;
4. destroys the right and the object.

Nothing is written to the system's authorization database. An own right with a timeout of 0 would need an entry there.

| Guarantee | Source |
|---|---|
| A call without the interaction flag fails with an error of its own if someone would have to be asked | `Authorization.h`, `kAuthorizationFlagInteractionAllowed`, `errAuthorizationInteractionNotAllowed` |
| The right gained in the call does not outlive it | `Authorization.h`, `kAuthorizationFlagDestroyRights` |
| Creating an object without asking for rights raises no dialog | `Authorization.h`, `AuthorizationCreate` |
| Reading a rule is open to everyone | `AuthorizationDB.h`, `AuthorizationRightGet` |
| One yes, one scan | Our own code: the answer is a return value, and the scan that asked holds the only slot |

The text of the dialog is written by the helper. It gives the number of folders, not their paths, and says that names, sizes and dates of everything inside are read, for one scan, and that nothing is changed.

If the scan is cancelled while the dialog is open, the helper process ends, and the dialog should go with it: there is no documented call that takes an open dialog away. A dialog without an answer counts as a no after five minutes; the no is sent, and a second later the process ends, so that an old dialog does not stand next to a new one.

### Registration

`HelperRegistration` tells whether the helper is unavailable in this copy (no Developer ID signature, not part of the build, or the app is not in the Applications folder), not registered, waiting for an administrator's approval in System Settings, of another version, or ready. Nothing registers by itself; `register()` and `unregister()` are for a request of the user. Registering goes through `SMAppService`, behind a protocol.

After an update the registration is that of the old helper. `SMAppService.h` recommends to unregister and register again, which `register()` does. To notice this, the app keeps a fingerprint of the helper and its launchd list in its preferences. The fingerprint is no security check. It is kept per user, the registration is for the whole Mac: after another user has registered an updated helper, the state is "another version" here although all is well, and registering again ends a scan the other user may be running. An error while registering is passed on, except while the approval is waited for.

### What only a signed copy can show

Tests, scripts and tools never register a job and never raise an administrator, Touch ID or keychain dialog; `check_privileges.py` keeps such calls in three small files and out of everything else. So these points are not covered by any test: that the dialog appears for every scan and how its text looks, that it disappears with the process, the approval in System Settings, and that two copies with the same Developer ID accept each other.

**A replaced helper** is the most important of them. The checks above protect the connection: the app does not talk to another program in the helper's place. They do not say which program launchd starts. `SMAppService.h` promises a check of the signature when the helper is registered and is silent about later starts. Whoever drags the app to the Applications folder owns its files, so a program running as that user may be able to put another file in the place of the helper. Whether macOS then refuses to start it as root has to be seen with a signed copy before a screen offers the registration.

### One scan

1. The request lists the topmost closed folder of each branch: path, device, inode and the UUID of the volume. Folders closed by privacy protection (`EPERM`), firmlinks and folders on other volumes are not asked for. The helper does not go through the disk again.
2. The helper checks the request, then takes the only scan slot; a second scan is refused as busy.
3. It makes sure that the rules of its own process are in effect (no downloads of dataless files, no automounts), then asks for the administrator's confirmation: once for every scan, before the first folder is opened. Without a yes nothing is opened, and a scan that was cancelled before that asks nobody. How the confirmation is obtained is a parameter (`AdministratorCheck`); the program uses `ConfirmationCheck`, described above.
4. Folder by folder: a path that leads to a network volume by the mount table is not opened. Any other is opened without following a link anywhere in it (`O_NOFOLLOW_ANY`); on the open descriptor the volume has to be local, and device, inode and, if the scan knew it, the volume UUID have to be those of the request. Then the directory reader of the normal scan reads it. No path is used after that. Each folder is opened on a thread of its own: if the volume does not answer, a cancel leaves that thread behind, and it counts as stuck like a worker.
5. The answer is sent in chunks. When it is complete the app merges it into a new tree.

The reading follows the rules of a normal scan with two differences. Firmlinks are not entered. Packages are marked by the app, so that the helper needs no lookup of document types.

### Messages

Flat records, little endian, without padding. A request has a version, a random scan number and the folders. An answer is a sequence of chunks, each with the version, the scan number and a running number, followed by whole records: a folder with its outcome, an item, or the end. The items of a folder come level by level, each pointing to its parent before it.

| Limit | Value |
|---|---|
| Folders in a request | 20,000, and 4 MiB in all; the rest stays unread |
| A chunk | 1 MiB |
| Chunks on their way | 4; the helper waits for an acknowledgement before it sends more |
| No acknowledgement | After 120 seconds the helper stops and its side of the connection is told to end it |
| All items of an answer | 1 GiB, counted as 56 bytes and the name: about 14 million items |
| Levels below a folder | 1,024 |
| A name | 1,023 bytes |
| Different devices of mount points | 64 |

A folder that does not fit what is left of the limits is left out as a whole and stays unread; the scan goes on with the next. The helper holds the tree of one folder at a time and writes nothing to disk.

Neither side trusts the other:

- **The helper** accepts only absolute paths below `/` without empty, `.` or `..` parts, in rising order, so that no path repeats or begins with another, and checks counts and lengths. A device and inode may appear only once. A folder inside another one is not recognised if the two paths are spelled differently (upper and lower case, the two paths of the Data volume); it would be read twice. The helper cannot tell whether a folder really is closed to the user: a confirmation covers every folder in the request, whatever it is.
- **The app** accepts only folders it asked for, in the order of the request, and checks counts, names, parents, flags and limits before an item is stored. Flags that the app sets itself are refused. Children are adjacent and there can be no cycles, since parents never go back and always point to an earlier item. Chunks of another scan are skipped; the first error makes the whole answer void.

Cancelling, or losing the connection, stops the workers and sends nothing more. The slot is free once the thread of the scan has left, so a start right after a cancel can still be refused as busy. System calls that do not return, and workers about to leave, can outlive it; with more than 16 of them stuck the next scan ends with `EBUSY`. Whatever goes wrong, the tree of the user's own scan is not touched.

### Merging

`ScanTree.adding` builds a new tree from the old one and the answer. Apart from the mark below and the firmlinks named here, it equals that of a single scan that could read everything: hard links, pure copies and linked folders count once across both readings by the same rule of path order, and totals, lower bounds, mount points and the list of unread folders follow from the new tree. Node numbers are different in the new tree, so a selection has to be found again by path.

- A folder the helper could not open stays unread: closed by permissions, closed by privacy protection (`EPERM`), or not readable if it is gone or is another folder by now.
- Below the Data volume, a folder that the first pass counted through its firmlink is not counted again.
- A firmlink whose own target was closed stays unread. In a scan of the start-up disk the contents are under the path on the Data volume; in a scan of a folder they are not asked for. A firmlink inside a closed folder is listed as not readable.
- If the scanned location itself was closed, the UUID of its volume stays unknown.

Every item that came from the helper, and every closed folder it read, is flagged `readByHelper`. The Trash policy refuses a flagged item, everything below it and every folder that holds one. The flag is part of the tree, so this does not depend on the helper still being there.

### What the missing parts have to do

- **The app** never links `AdminScanHelper`; a test looks for the import. Code that uses `AdminScanClient` goes under `#if ADMIN_SCAN`.
- **The screens** offer registering only when the user asks for it, and make use of every state above, also after an update.
- **A review made before the merge** knows nothing of the mark: a folder that held an unread part then can still be confirmed and moved. So pending reviews have to be withdrawn before the merged tree is shown, and no merge may be shown while a move runs.
- **Items moved since the scan** are only missing in the `TreeOverlay`, not in the tree below it. They are in the merged tree again and have to be taken out by path.

### Measurements

`admin-scan-bench` makes up 1,010,100 entries (110,100 folders; of the files 5 % hard links and 10 % copies). Release build, Apple silicon, median of three runs, memory above what was in use before:

| Step | Time | Peak memory | Kept |
|---|---|---|---|
| Helper: write 1,010,100 items as chunks | 0.21 s | under 1 MB | none |
| App: check 74 MB in 72 chunks | 0.08 s | 76 MB | 76 MB until merged |
| App: merge into a tree of 3 nodes | 0.13 s | 135 MB | 76 MB |
| App: merge into a tree of 1,010,103 nodes | 0.29 s | 283 MB | 155 MB |

The times leave out the listing itself, which costs what a normal scan costs, and the transport between the processes.

```bash
swift build -c release --package-path Packages/Core --product admin-scan-bench
MallocLargeCache=0 Packages/Core/.build/release/admin-scan-bench
```

## Access guide and unread folders

macOS has no public way for an app to ask whether it has Full Disk Access, so the app never asks and never says that access was given. It reports what a scan could not read.

- **Explanation.** Before the first scan of a whole volume the app explains why access helps, that nothing it reads leaves the Mac and that scanning without it works. Going on without access is a button of the same size. It is shown once for the start-up disk and once for other disks, and not for other disks once it was seen for the start-up disk (flags in the user defaults, set when the user goes on or opens the settings; opening the settings from the guide sheet sets the start-up disk's flag, only opening and closing the sheet sets nothing). The same text is reachable later from the Help menu, the footer, the unread list, the "not seen" line, an unread row's detail and the "nothing could be read" screen. The start screen links to it only until the explanation was seen for the start-up disk, so that the link does not read as access still missing.
- **By system version** (`PermissionGuide`, the version is its input): before macOS 27.3 the button opens the Full Disk Access page. From 27.3 on, that link is no longer supported ([release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes)), so it opens Privacy & Security and the steps are written out, following [Apple's article](https://support.apple.com/149699) on choosing folders or bypassing protections.
- **Unread folders** (`UnreadFolders`) are collected off the main thread when a scan ends, by reason: privacy or system protection (`EPERM`), file permission (`EACCES`) and read errors. The two permission kinds are never merged: access settings cannot lift file permissions. Folders are all counted and up to 1,000 paths per reason are listed, in path order; unread files and items of unknown type are only counted. No size is estimated. The list takes the place of the detail panel, and choosing an entry selects it in the main list.
- **Not seen by the scan** names only the reasons that the result shows (kinds of unread items, a rise in use during the scan), plus snapshots and file system data, which cannot be checked. No share is claimed for any of them.

## Screens

The app turns downloading of dataless (iCloud) files off at launch, before anything is read, and then creates the one Trash service it uses. What it can change on a disk is moving items to the Trash, as described below.

**Session** (`SessionModel`): one window that shows the start screen, a running scan, the result or an error.

- The start screen lists the local disks that are browsable, with size, used space and its percentage, free and purgeable space, and says when a disk is view only (not APFS or HFS+, or read only and not the start-up disk). A folder can be chosen or dropped on the window.
- The disk cards are equally wide, those of a row equally tall, and line up with the drop zone: as many columns as disks, at most three and at most as many as fit at 300 pt, four disks as 2 + 2; a last row that is not full is centred (`CardGrid` in `BrowseCore`). A line never ends between a size's number and its unit.
- A chosen location is looked at off the main thread. A file, a folder that is gone and a folder on a network volume are refused with an explanation, and a result already on screen is kept. While a location is being looked at, the choice can be taken back.
- The open panel is told neither to download items that are not on this Mac nor to resolve iCloud conflicts.
- A drop whose address arrives after the user went back or chose again is ignored.
- A disk listing that takes over ten seconds is no longer waited for, and at most two are under way.
- A running scan is not given up for another choice or drop; it has to be cancelled first. A choice made on a refusal brings the kept result back while the new location is looked at; one made on the start screen shows the scanning screen at once, whose Cancel takes it back.
- **Kept result.** "Back to Start" keeps the result on screen in memory, with its access lease; one result at most, never written to disk. The start screen shows it above the disk cards: the scanned place, when it was scanned (`BrowserModel.scannedAt`; today, yesterday or the date) and "Back to Result", which is also in the File menu (⌘]). Return still scans the start-up disk. Returning scans nothing: it is the same tree with the same selection, and what was moved to the Trash stays shown as moved; a later move is checked against the disk as any other. A refused choice and the access explanation lead back to it too. It is dropped, and its lease released, when the location of a new scan is accepted (not for a choice that is refused, explained first or cancelled while still looked at, also while it is looked at again after the explanation), when its volume is ejected or renamed, and when the app quits. So a cancelled or failed scan leaves nothing to go back to, and no second result is kept. A tree can still outlive its result for a while: the task of a scan of a whole volume holds it until the disk figures are measured, so a rescan or another scan made meanwhile can have two trees in memory.
- Progress and results are applied only if their scan is still the current one, so a cancelled scan cannot write into the window. Cancelling returns to the start screen at once. The percentage is shown for a whole volume only and stops at 99.
- A result or scan is dropped when its volume is ejected or renamed: the paths of the tree are gone.
- The figures of the disks are read again on every return to the start screen and when the app becomes active.
- When the root of a volume is scanned, the volume is measured before the scan and again after it, off the main thread. The list shows at once; the figures follow and belong to that result only, so a rescan or an ejected disk leaves none behind. The header of the result gives them in short, in the longest form that fits, and the detail panel gives them in full while the root is selected. A scan of a folder has none.
- Every `ScanError`, and a scan that found nothing, has a message that says what to do (`Problem`).

**Sizes in the panel.** The space on disk is shown for everything, the length of a file for files only: the total length of a folder or disk counts sparse files and files that are only in iCloud in full and can be larger than the disk. When a file is at least twice as long as its space on disk, and at least 100 kB longer, the panel says why if the scan knows: it is stored compressed (`UF_COMPRESSED`) or has empty parts (`EF_IS_SPARSE`; the `readdir` fallback does not see this one). For a file that is not local or is counted elsewhere the sentence of that state says it.

**Browsing** (`BrowserModel`): the single owner of the selection and the open folders, shared by the list, the detail panel and the charts. It reads the tree through `TreeReading` only. The root is the first row, open and selected. Several rows can be selected; the panel and the charts follow one of them, and rows hidden by closing a folder leave the selection. Rows are the items of `FolderGrouping`, largest first, with the group row where its total falls. A group that holds an item with a missing size is marked "at least" and "partly read". It can also select an item and open the folders above it, and open a group of a folder and scroll to its largest item; the charts use these. After a move the tree is replaced by one without the moved items (`RemovableTree`): totals and selection follow, and `treeRevision` tells a view to build itself anew.

**Charts.** The detail panel starts with a chart of the shown folder: the node view or the half ring. The node view comes first; the last choice is remembered. `ChartScene` (`BrowseCore`) turns a layout into elements with the names, sizes, states and shares of the list, and says what is at a point, which element shows the selection, what a click does and where the arrow keys go. `ChartView` (`App`) draws it with AppKit.

- The list and the charts share the one selection of `BrowserModel`. A click on a node or arc selects the item and opens its parents, the centre node leads to the parent folder, and a group opens its folder in the list and scrolls to its largest item. A selected file shows its folder, with the file framed; an item without a shape of its own frames its group.
- A scene is made from the tree again only when the folder, view or `treeRevision` of the model changes; on a new size alone the same layout is placed again, so a window or divider drag reads no tree. A click on a scene of an older tree does nothing. Whoever replaces the tree raises `treeRevision`, so no item that is gone stays in a chart. With several rows selected the chart follows the lead row, and a click in the chart leaves one row selected.
- The drawing is one layer, redrawn only when the picture changes (folder, contents, size or view), with the appearance or with a display setting. Selection, hover, keyboard focus, the mark of a right click and the tag with name and size are a second layer above it. The tag stays narrow and cuts a name of more than three lines in the middle; it names what a command would act on, or else what the pointer is on. A change of folder fades briefly, not with Reduce Motion.
- The tones are those of the list. What was not read at all has strong hatching and what was read in part a faint one on its own tone (`UnreadPattern`), so that neighbouring arcs stay apart and the two differ without colour; items that may share blocks are dotted, the centre node never. With Increase Contrast the dots take the background colour on the fills the pattern colour does not stand out from. The largest item and the largest inside it are blue; with Differentiate Without Colour they also carry a line inside, and the caption says so.
- The half ring keeps the scale of 6 rings and cuts off the room of empty outer rings, down to 3. Arcs are parted by filling them a little smaller, as stroking their outlines takes far longer.
- Arrow keys move among the elements and a dashed outline shows the focus, also when it comes by Tab. Return and Space press the focused element only; Escape drops the mark, or the frame that stands in for it, and gives the focus back to the list; Return and Space first bring a mark that is out of sight back. A mark that the panel scrolls or resizes out of sight cannot be moved, and the command does not turn to the selection; the menu says why. When the marked item leaves the picture, the mark goes to the selected element or the centre node, or is taken away and a frame round the chart shows where the keyboard is. Each element is an accessibility element with name, size, share and state, pressable, with "Show in Finder" and, where a move is allowed, "Move to Trash…" as actions.
- A right click opens a menu for the clicked element alone, "Select", "Show in Finder" and "Move to Trash…", and does not change the selection; the element is marked while the menu is up.

**Panel width** (`ChartPanel`, `ChartSplit`): the panel takes two fifths of the window, between 380 and 760 points. The divider can be dragged, keeping at least 440 points for the list; a double click returns to the automatic width. A node view that does not fit in a low window is scaled down, to no less than 85 %; what still does not fit is reached by scrolling the panel. In a panel lower than 780 points the name, size, "Show in Finder" and "Move to Trash…" stay in a bar at its bottom, so they are reached without scrolling. The chart is fitted into what is left above the tallest bar seen at that width, so it keeps its size as the selection changes.

**List** (`OutlineList`): an `NSOutlineView`, not a SwiftUI table, because selection is a grey row with an edge and no colour. Cells place their own views instead of using Auto Layout. The number of rows is bounded by the grouping rule, not by the size of a folder. The largest item of the shown folder, and the largest item in that one, have a blue bar. Special states are written in words (a copy counted elsewhere says so, and the panel adds that removing it frees little or nothing); unreadable items are also hatched and items that may share blocks dotted. VoiceOver reads name, size, share of the parent and state; the level and whether a row is open come from the outline view. A row has "Show in Finder" and, where it applies, "Move to Trash…" as actions; a group row can be pressed. Tab leaves the list for the next view, and a frame shows that the keyboard is in it.

**Colours** (`Palette`): fixed tones for light, dark and Increase Contrast, with tests of their contrast. The largest and item bars have at least 3:1 against the background and against a selected row. The group bar is fainter (2.1:1 on the light background, less on a selected row); its row and size say the same in text. In the normal appearances the deeper levels of a chart and the "smaller items" tone are below 3:1 as well (down to 1.5:1); names, sizes and VoiceOver carry the same. With Increase Contrast every chart fill has at least 3:1. The app asks `NSWorkspace` for the display settings (`DisplayOptions`) besides the appearance.

**Keyboard and menus** (`AppCommands`). Every action done with the mouse is in the menu bar or on a key: choose a folder (⌘O), scan a disk, scan again (⌘R), back to the start and back to the kept result (⌘[ and ⌘], localised by macOS to the keyboard layout), Show in Finder (⇧⌘R), Move to Trash (⌘⌫), the two chart views (⌘1, ⌘2), the width of the panel (⌥⌘←, ⌥⌘→, ⌥⌘0), the unread folders (⇧⌘U) and the access guide (Help). Commands of the result are off while a sheet is up (`commandBrowser`). Escape closes one thing at a time. The buttons of a confirmation are reached with the macOS "Keyboard navigation" setting; no key confirms a move.

**Announcements.** `Announcer` posts what VoiceOver should say on its own: the start and end of a scan, its progress at intervals (`ScanAnnouncements`: quarters of a disk, a folder scan every 30 seconds, at least 10 apart; the message that a scan is finishing follows at once), the question and result of a move, and an item asked for that is gone.

**Text.** `BrowseCore` returns keys of the app's string catalog (the English sentence); a test checks that each has both languages.

### Moving from the app

`TrashFlow` (in `BrowseCore`) is the state of a move: idle, checking, confirmation, moving, result. The sheet that shows it belongs to the window, above the screens, so that a result stays when the scanned disk is ejected.

- **Command.** "Move to Trash…" is in the File menu (Command-Delete), in the context menu of the list and of the charts, in the detail panel and among the VoiceOver actions of rows and chart elements. It only asks for a review. With the keyboard focus in a chart, the menu command and ⌘⌫ are about the marked element (`ChartTarget`) and never about the selection behind it: the element is revealed and becomes the one selected row before the review opens, and a target from an older tree or another scan is refused. A group node, a group arc and the centre are never moved from a chart. It is off for the scanned location, a group row, a mount point, what is under "Other system data", view-only disks, while the list of unread folders is in place of the detail panel (what is selected is not written there), and while a location is being looked at, a scan runs, the access guide is shown or another move is open; the access guide does not open while the sheet of a move is up; where the reason is not obvious, the panel and the context menu say it (with the unread list open there is no panel, so only the context menu).
- **Review.** `TrashService.review` runs off the main thread and can be cancelled. A selected item inside a selected folder that may be moved is not moved on its own. A selected folder that holds a selected item the review blocks is left in place too, unless the item is blocked only for being inside a package.
- **Confirmation.** Number, names, locations and total size of what will be moved; warnings with a count and examples, items with a warning first; blocked items with their reason, which are never moved. The space that emptying the Trash frees is the "at least" figure read from disk, never the size in the list. Cancel is the default button, the move button has no key and it cannot be pressed during the first second. `TrashFlow.confirm` is the only code that turns a review into an order to move, and only that button calls it.
- **Move.** Off the main thread. Meanwhile no other scan, choice or move starts, the sheet and the window cannot be closed, quitting is refused (also while an unclear result is open) and the system is told not to end the app by itself. The tree without the moved items is made off the main thread too.
- **Result.** What was moved, what was not and why, and unclear outcomes first. Outcomes after which the list may be wrong offer a new scan; an item with a new warning can be reviewed again. Neither is offered once the scanned location has left the screen. The app never empties the Trash; "Open Trash" opens it in Finder.
- **After a move.** A strip under the list says how much was moved to the Trash since the scan (data shared by hard links or copies counts once), and that space is freed only by emptying it; whether the Trash was emptied later is not read. The list of unread folders is collected again from the new tree and closes if it is open; the reasons under "Not seen by the scan" stay those of the scan, like its figure. The figures of the disk stay those of the scan, and the panel says so.

### Rendering the screens

`make build`, then `scripts/render_screens.sh <folder>` draws every screen from made-up data into PNG files, in both languages and four appearances. The two high contrast ones use the app's own high contrast tones: off screen macOS gives the plain appearance back, so the system's own colours stay ordinary there. They include the Settings window in each state and the strips of the update check, also in the smallest window.

`scripts/render_screens.sh <folder> timing` measures the list on a made-up tree with 100,000 items in one folder, and the charts: drawing 1,499 arcs into an off-screen backing store at 2x, laying out, hit testing and hover.

`scripts/render_screens.sh <folder> clicks` sends real events to views that are not shown:

- Clicks: a group row with mouse events taken from the app's event queue, hit-tested and handed to the view's `mouseDown`; the context menu, a selection of several rows, and that the list loses a moved row without jumping; clicks, hovering, typing and dragging in the charts and on the divider.
- Keys: in a process with the app's real menu bar, the whole flow is driven with key events, from the start screen through a stand-in scan, both charts, the Trash sheet with a stand-in service, the unread list, the access guide, a rescan, the Settings window and the update strips (with a stand-in network, clipboard, browser, Terminal and reopening; the menu's "Check for Updates…" and the restart are driven too; the menu's opening of the Settings window is one of the stand-ins and needs a try in the app). It also tries the chart's context menu and the VoiceOver actions, walks the accessibility tree of every screen and fails on a control without a name. The trees are written to `accessibility.txt` in the folder. The window is ordered in, unseen, so that sheets open.

The tool compiles the app's sources without its entry point, shows nothing on screen, reads no files of the user, uses no network and needs no permission. The display has to be awake: asleep, scrolling takes no effect and the checks of a mark scrolled out of sight fail.

## Settings and language

The Settings window (⌘,) has two groups: language and, in a build with the update check, updates. **Language:** System (default), Türkçe or English. The choice is the `AppleLanguages` key in the app's own preference domain, the key System Settings writes for a per-app language, so either place shows the other's choice; "System" removes it. Only that domain is read, because the global one holds the system's order of languages. Numbers and dates keep following the region of the system. The new language applies after a restart, which the window offers. Esc closes the window wherever the focus is (a view takes it as a key equivalent); while the restart question is open, the first Esc only cancels the question.

**Restart** is a quit followed by a new launch, so it obeys the rule of quitting: it is refused while a move runs or an unclear result is open. With a running scan or a result, also one kept on the start screen, it first says what is lost and asks again; the question goes when there is nothing left to lose or the restart becomes refused. The app is opened again only once quitting is certain (`applicationWillTerminate`), through Launch Services, so a refused quit never leaves two copies and no child process is started.

## Update check

`UpdateCheck` is the only code that uses the network. The App target compiles it in with the condition `UPDATE_CHECK`; a store build leaves out the condition and the product, and no update code remains.

- **When.** By button ("Check for Updates…" in the app menu and in Settings), and automatically at most once a day, only after the user said yes. The app asks once, in a strip on the start screen; Settings changes the answer. With the clock set back by a day or more, one check runs and the day starts again.
- **The request** is one HTTPS GET of GitHub's "latest release" of the repository, in a new ephemeral session without cookies, cache or credentials. `User-Agent`, `Accept`, `Accept-Language` and `Accept-Encoding` are fixed, so GitHub is sent neither the version of the app or of macOS nor the language of the user. (A proxy sees what macOS itself writes to it.) It has a time limit, a redirect is followed only to the same host over HTTPS, and an answer over 512 KB is cut off.
- **The answer.** Only the tag is used, and only if it is `v` and three numbers; drafts and pre-releases do not count. No link and no text of the answer is used or shown: the address of the release page is built from the fixed repository and the checked numbers. Older and equal versions are "up to date" (a release candidate carries the number of its final version, so it is not told of that one); 404 is "nothing released yet"; 403 and 429 are a rate limit. The automatic check is silent about errors.
- **A newer version** is shown in Settings and as a strip on the start screen, which can be dismissed for that version. A button opens the release page. If the cask is installed (a folder for the slug in the Caskroom of `/opt/homebrew` or `/usr/local`), the command `brew upgrade --cask` is shown with buttons that copy it and open Terminal; nothing is scripted.
- **Nothing is downloaded, installed or run.** In particular the app never runs `brew`: a child process of an app with Full Disk Access can inherit that access, and Homebrew runs code of many packages. Installing an update stays with the user, in Terminal or with the file from the release page.

The repository is named in `Config/App.xcconfig` (`RELEASE_OWNER`, `RELEASE_SLUG`), which the release scripts check against the repository they run in.

## Rules

These hold for all code, existing and planned.

- **Local only.** Files are read on this Mac and nothing about them leaves it. Network volumes are not scanned in the first release.
- **Trash only.** The app only ever moves items to the Trash, after confirmation. It does not delete permanently, and protected locations are blocked.
- **Administrator rights only to read, and only when asked.** They belong to one small program that offers a single read-only scan, in the direct channel only. It reads nothing without a fresh confirmation, and no test, script or build step uses such rights.
- **One connection only.** The check for a new version is the only network use, in the direct channel only and never before the user agrees or asks (below). No telemetry, no built-in updater.
- **No signing secrets in the repository or on GitHub.** Builds here are signed ad hoc; release signing happens on the owner's machine ([releasing.md](releasing.md)).
- **Two languages.** User-facing text exists in English and Turkish. The build checks enforce this for localizable strings in the app target; a test covers the keys that `BrowseCore` returns.
