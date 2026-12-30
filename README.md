# disk-usage-app

A native macOS app that shows what is using your disk space: an expandable list sorted by size, with a chart of the selected folder.

**Status:** early development, nothing to install yet. The app scans a disk or a folder, lists it by size, lists the folders it could not read with a guide to allowing access, and moves items you choose to the Trash after a confirmation, and draws the selected folder as a node view or a half ring that shares the selection with the list. Its Settings window chooses the language and whether to check for new versions. The whole flow works with the keyboard and with VoiceOver. `disk-usage-app` is a working title.

Planned for the first release:

- macOS 15 or later, Apple silicon and Intel
- Scans a disk or a single folder and lists the folders it could not read
- Moves items to the Trash only, after confirmation; system locations are blocked
- No usage data collection. The only network connection is the check for a new version: it is off until you agree or press the button, asks GitHub for the number of the latest release and sends nothing about your disks or you (GitHub sees your IP address, as with any connection). It downloads and installs nothing
- English and Turkish, following the system or chosen in Settings

## Building from source

You need Xcode 27 or later, including its command line tools. No signing identity or developer account is needed.

```sh
make build   # universal app in build/DerivedData/Build/Products/Release/
make test    # package tests and tests of the check and release scripts
make check   # formatting, translations and personal data
```

`make format` rewrites Swift files in the project style.

To have `make check` also search for words that must not appear in this repository, such as your own name, put one regular expression per line in `.personal-data-patterns`. The file is ignored by git.

## Releases

Nothing has been released yet. [docs/releasing.md](docs/releasing.md) describes how releases will be built, signed and notarized, and what you will be able to verify.

## Layout

See [docs/architecture.md](docs/architecture.md).

## License

[MIT](LICENSE)
