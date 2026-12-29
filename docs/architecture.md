# Architecture

A native macOS app (macOS 15 or later, universal binary, Swift 6 language mode) with no third-party dependencies.

## What exists today

| Part | Contents |
|---|---|
| `App/` | Thin SwiftUI app target: one window and the string catalog (English and Turkish) |
| `Packages/Core` | Local SwiftPM package. Its only module, `ScanCore`, holds the size formatting rule |
| `Config/App.xcconfig` | Product name, bundle identifier, version and deployment target |
| `scripts/` | Translation check and personal data check |

`App.xcodeproj` uses a file-system-synchronized folder for `App/`, so adding a file there does not change the project file.

## Planned modules

Each is added to `Packages/Core` when it has real content.

| Module | Planned responsibility |
|---|---|
| `ScanCore` | Also: directory reader, workers, tree, read-only tree interface, size rules |
| `VolumeInfo` | Volume capacity, mount points, firmlinks |
| `RingLayout` | Half ring arc layout and hit testing, as pure functions |
| `TrashCore` | Protection policy, verification, Trash service, overlay for moved items |
| `FileAccess` | Location selection, access lifetime, permission guidance |

The screens and the half ring view will live in the app target.

## Rules

These hold for all code, existing and planned.

- **Local only.** Files are read on this Mac and nothing about them leaves it. Network volumes are not scanned in the first release.
- **Trash only.** The app will only ever move items to the Trash, after confirmation. It will not delete permanently, and protected locations will be blocked.
- **No network.** No connections, no telemetry, no built-in updater.
- **No signing secrets in the repository or on GitHub.** Builds here are signed ad hoc; release signing happens on the owner's machine.
- **Two languages.** User-facing text exists in English and Turkish. The build checks enforce this for localizable strings in the app target only.
