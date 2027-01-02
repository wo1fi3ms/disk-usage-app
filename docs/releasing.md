# Releasing

How a release of this app is made, and what you can and cannot verify about it. Nothing has been released yet. For `v0.1.0-rc.1` the tag, the build, the attestation, signing, notarization, stapling and Gatekeeper's check have run once; the final comparison then refused because of a bug in the comparison script, fixed since, so nothing signed was uploaded and nothing was published.

## In short

1. The maintainer puts a tag, `vX.Y.Z` or `vX.Y.Z-rc.N` for a pre-release, on a commit of `main`.
2. GitHub Actions ([release.yml](../.github/workflows/release.yml)) tests and builds the app without a signing identity, attests the build and opens a **draft** release.
3. The maintainer reads the changes since the last signed release, then runs [scripts/sign-release.sh](../scripts/sign-release.sh) on their own Mac. It signs the app, has Apple notarize it and adds it to the draft.
4. The maintainer publishes the draft by hand. [homebrew.yml](../.github/workflows/homebrew.yml) then updates the Homebrew cask; pre-releases are skipped.

The app holds two programs: the app itself and the helper of the administrator scan, which would run with root's rights once registered ([architecture.md](architecture.md)). No screen uses the helper yet. Every step below covers both.

The signing key never reaches GitHub. It is in a keychain of its own on the maintainer's Mac, locked except while a release is being signed.

## What you can verify

A release has two archives:

| File | What it is |
|---|---|
| `disk-usage-app-<version>.zip` | The app to install: signed with a Developer ID, notarized by Apple, with Apple's ticket stapled to it |
| `disk-usage-app-<version>-unsigned.zip` | The build it was made from. Its signature is ad hoc, that is, without an identity. For checking only |

Run the commands in a clone of this repository, at the tag.

**The unsigned archive came from the release workflow of this repository.** The attestation names the repository, the workflow, the tag and the commit:

```sh
gh attestation verify disk-usage-app-<version>-unsigned.zip --repo wo1fi3ms/disk-usage-app \
  --cert-identity "https://github.com/wo1fi3ms/disk-usage-app/.github/workflows/release.yml@refs/tags/v<version>" \
  --source-digest "$(git rev-parse HEAD)"
```

**The app was signed with a Developer ID and notarized.** These commands accept an app of any developer with such an identity; the team id to expect will be added here with the first release. Unpack the signed archive, then:

```sh
codesign --verify --deep --strict --verbose=2 <App>.app
xcrun stapler validate <App>.app
spctl --assess --type execute --verbose=2 <App>.app   # should say: source=Notarized Developer ID
```

**Both archives hold the same app.** This is what ties the signed app to this repository:

```sh
scripts/verify-release.sh disk-usage-app-<version>.zip disk-usage-app-<version>-unsigned.zip
```

The script works on copies, in this order:

1. refuses extended attributes and access control lists on any file, folder or link of either copy, because they are not compared. The release archives are packed without them. Two attributes that macOS adds by itself when it unpacks are ignored: `com.apple.provenance`, and `com.apple.quarantine` for a downloaded archive;
2. removes Apple's stapled ticket from the signed copy;
3. requires a valid signature on every piece of code in both copies (`codesign --verify --strict`). This also refuses data appended after a signature or placed between the architectures, and extra files in a `_CodeSignature` folder, which removing the signature would otherwise drop in silence;
4. notes identifier, signature flags and entitlements (as XML and as DER) of every piece of code, for each architecture. An identifier may hold only letters, digits, dots, hyphens and underscores;
5. removes the signature and then gives both copies the same ad hoc signature. Signing over the old signature is not enough: a Developer ID signature is much larger than an ad hoc one, and remains of it stay at the end of the new signature;
6. compares what is left byte by byte, with file names, permissions and targets of links, and compares what was noted in step 4. The only flags that may differ are the two that say who signed (`adhoc`, `linker-signed`).

It exits with 0 if both hold the same app, 1 if they do not and 2 if they could not be compared.

The comparison was tested with ad hoc signatures made large on purpose. The maintainer also signed a copy of the unsigned build of `v0.1.0-rc.1` with the Developer ID (secure timestamp, not notarized): the earlier script refused it as it did the release candidate, the fixed script accepts it, and refuses it with one byte changed. The fixed script has not yet been run on a notarized and stapled app.

**The app holds only the expected files.** Run on the unpacked signed app:

```sh
python3 scripts/check_bundle.py --stapled <App>.app
```

It compares the bundle with the exact list of files, requires the launchd list of the helper to be the expected one to the last key, checks that both programs have the identifiers derived from `Config/App.xcconfig` and no entitlements, and that the helper links only the libraries it needs, each in every architecture. The release workflow, the signing script and the check of the signed archive run it, too, so an extra program stops a release.

## What you cannot verify

- **The attestation does not cover the signed archive.** It is made outside GitHub Actions. What ties it to the source is the comparison above.
- **The comparison does not cover the whole signature.** Signatures and Apple's ticket differ by nature. Apart from identifier, flags and entitlements, what a signature says is not compared: requirements, launch and library constraints, the runtime version, the XML copy of the entitlements (`codesign` reads them from the DER form), certificates, timestamp, and unused bytes in the space reserved for the signature.
- **Building the app yourself does not give the same file.** Two builds of the same commit in different folders differed. You can compare the source, not your own build with ours.
- **An attestation says where a build came from, not that the code is harmless.** The same goes for notarization: Apple scans for known malware and does not review the app.
- **That the maintainer read the changes** before signing is a rule of the process. The script asks for it; no file proves it.

## For the maintainer

### Before a tag

- `MARKETING_VERSION` in [Config/App.xcconfig](../Config/App.xcconfig) is the version of the tag. A pre-release has the version it leads to: `v1.2.0-rc.1` needs `1.2.0`. The update check compares numbers only, so a copy of a release candidate is told it is up to date when the final version comes out; install that one by hand.
- Product name, bundle identifier, `RELEASE_SLUG` and `RELEASE_OWNER` are in the same file. The slug is the name of the repository, of the archives and of the cask. Owner and slug are also the repository the app's update check asks, so the workflow stops if either differs from the repository it runs in. `sign-release.sh` additionally pins the owner itself, so that a tag cannot point its checks at another repository: after a move to another owner, change both.

A file that is new in the bundle, such as an icon or another language, has to be added to the list in [scripts/check_bundle.py](../scripts/check_bundle.py); otherwise the build is refused.

The workflow refuses a tag in another form, a tag that differs from the app version and a commit that is not on `main`. If it fails after the draft exists, delete the draft before running it again: there may be only one release for a tag.

### Signing

Settings are read from `~/.config/release-signing/config`, outside the repository. It holds no password:

```text
IDENTITY_SHA1=<SHA-1 of the Developer ID Application certificate, 40 characters, capitals>
TEAM=<team id>
KEYCHAIN=<full path of the separate .keychain-db file>
NOTARY_PROFILE=<name given to notarytool store-credentials>
```

**First read, then run.** The signing script is part of what is being released, so a review that it leads through would prove nothing: a changed script could show a harmless diff. Take a fresh clone of the tag and run nothing from it yet:

```sh
git clone --branch v<version> https://github.com/wo1fi3ms/disk-usage-app.git signing
cd signing
tail -n 1 ~/.config/release-signing/signed-commits   # tag and commit signed last on this Mac
git -c color.ui=never -c core.pager='less -+R' diff --no-ext-diff --no-textconv <commit> HEAD
git diff --numstat <commit> HEAD | grep '^-'         # files the diff does not show; open them one by one
```

The first time there is no such file. Then the whole source is new, and `<commit>` is the empty tree, `4b825dc642cb6eb9a060e54bf8d69288fbee4904`.

Read **all of it**, `scripts/` and `.github/` first. Then close coding agents and other programs and sign, in a terminal:

```sh
scripts/sign-release.sh v<version>
```

The script, in this order:

1. checks that this copy is unchanged, at the commit the tag has on GitHub, and that the commit is on `main`;
2. downloads the unsigned archive from the draft, verifies the attestation for repository, workflow, tag and commit, and refuses a bundle with an unexpected file, launchd list or entitlement;
3. shows the range that should have been read and goes on only when the tag is typed as confirmation;
4. opens the keychain. `security` asks for the password itself; the script never sees it. `codesign` finds only keychains on the user's search list, so the keychain is added to it now and taken off again when it is locked;
5. signs the helper first, then the app, with the hardened runtime and a secure timestamp, and locks the keychain;
6. checks that the signed app equals the attested build, before anything goes to Apple;
7. opens the keychain again, so the password is asked a second time (a mistyped one can be tried again, three times in all), sends the app to Apple and locks the keychain;
8. waits for Return, opens the keychain again, reads Apple's log and locks the keychain. If Apple is not ready, it asks again;
9. staples the ticket, packs the app again, and checks that archive: the exact files, signature, team and identifier of both programs, version, ticket, Gatekeeper, and that it equals the attested build;
10. adds it to the draft, notes the commit as signed and prints the SHA-256 of the archive.

When macOS asks whether `codesign` may use the key, choose **Allow**, never **Always Allow**. The keychain is locked on every way out: success, error, Ctrl+C, a closed window. Only a killed process or a crash gets past that, so the keychain should also be set to lock itself: `security set-keychain-settings -l -u -t 1200 <full path of the separate .keychain-db file>`. Without the path the command changes the login keychain.

The script never publishes. Compare the SHA-256 with the one on the release page, then publish there.

### Homebrew

The cask changes only for a published release with a stable version, and only after these were checked on the file users will download: the exact files, signature, team (repository variable `SIGNING_TEAM_ID`) and identifier of both programs, app version, stapled ticket, and that it holds the same app as the build attested for this very tag. An older version never replaces a newer one. The cask file itself has to be in the tap already; the workflow changes its `version` and `sha256` lines and nothing else. Run by hand with `dry_run` on, it does everything but push, and accepts a pre-release too.

### Settings on GitHub the pipeline relies on

The workflow files cannot protect themselves: whoever can push a `v*` tag can also change what runs for it. These settings close that and are made by hand:

- a ruleset for `main`: pull requests only, with `ci-ok` required;
- a ruleset for `v*` tags that restricts creating, moving and deleting them;
- the environment `release`, limited to `main` and `v*` tags, with a required reviewer. It holds the deploy key of the tap, `TAP_DEPLOY_KEY`;
- immutable releases, so that a published file or tag cannot be replaced.

An administrator can change all of them, so a login with that right does not belong in the hands of a program.

### What this does not protect against

A process that runs as the maintainer on the same Mac can change files, imitate prompts or use the maintainer's GitHub login, also to write to the tap directly. A separate keychain, a password for every release and a closed set of programs make that harder. They do not rule it out.
