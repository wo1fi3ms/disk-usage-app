# Releasing

How a release of this app is made, and what you can and cannot verify about it. Nothing has been released yet; the parts that need a signature, Apple or a real tag have not run so far.

## In short

1. The maintainer puts a tag, `vX.Y.Z` or `vX.Y.Z-rc.N` for a pre-release, on a commit of `main`.
2. GitHub Actions ([release.yml](../.github/workflows/release.yml)) tests and builds the app without a signing identity, attests the build and opens a **draft** release.
3. The maintainer reads the changes since the last signed release, then runs [scripts/sign-release.sh](../scripts/sign-release.sh) on their own Mac. It signs the app, has Apple notarize it and adds it to the draft.
4. The maintainer publishes the draft. [homebrew.yml](../.github/workflows/homebrew.yml) then updates the Homebrew cask; pre-releases are skipped.

The signing key never reaches GitHub. It is in a keychain of its own on the maintainer's Mac, locked except while a release is being signed.

## What you can verify

A release has two archives:

| File | What it is |
|---|---|
| `disk-usage-app-<version>.zip` | The app to install: signed with a Developer ID, notarized by Apple, with Apple's ticket stapled to it |
| `disk-usage-app-<version>-unsigned.zip` | The build it was made from. Its signature is ad hoc, that is, without an identity. For checking only |

**The unsigned archive was built by this repository.** The attestation names the repository, the workflow, the tag and the commit:

```sh
gh attestation verify disk-usage-app-<version>-unsigned.zip --repo wo1fi3ms/disk-usage-app \
  --cert-identity "https://github.com/wo1fi3ms/disk-usage-app/.github/workflows/release.yml@refs/tags/v<version>"
```

**The app was signed with a Developer ID and notarized.** Unpack the signed archive, then:

```sh
codesign --verify --deep --strict --verbose=2 <App>.app
xcrun stapler validate <App>.app
spctl --assess --type execute --verbose=2 <App>.app   # should say: source=Notarized Developer ID
```

**Both archives hold the same app.** In a clone of this repository, at the tag:

```sh
scripts/verify-release.sh disk-usage-app-<version>.zip disk-usage-app-<version>-unsigned.zip
```

The script gives both copies the same ad hoc signature, removes Apple's ticket and compares what is left byte by byte, with entitlements and file permissions. That this works was tested with ad hoc signatures of very different sizes, and by signing copies of already notarized apps again: nothing of the old signature stayed behind. It has not been run on a release of this app yet.

## What you cannot verify

- **The attestation does not cover the signed archive.** It is made outside GitHub Actions. What ties it to the source is the comparison above.
- **Building the app yourself does not give the same file.** Two builds of the same commit in different folders differed. You can compare the source, not your own build with ours.
- **An attestation says where a build came from, not that the code is harmless.** The same goes for notarization: Apple scans for known malware and does not review the app.
- **That the maintainer read the changes** before signing is a rule of the process. The script asks for it; no file proves it.

## For the maintainer

### Before a tag

- `MARKETING_VERSION` in [Config/App.xcconfig](../Config/App.xcconfig) is the version of the tag. A pre-release has the version it leads to: `v1.2.0-rc.1` needs `1.2.0`.
- Product name, bundle identifier and `RELEASE_SLUG` are in the same file and nowhere else in the pipeline. The slug is the name of the repository, of the archives and of the cask; the workflow stops if it differs from the repository.

The workflow refuses a tag in another form, a tag that differs from the app version and a commit that is not on `main`. If it fails after the draft exists, delete the draft before running it again: there may be only one release for a tag.

### Signing

Settings are read from `~/.config/release-signing/config`, outside the repository. It holds no password:

```text
IDENTITY_SHA1=<SHA-1 of the Developer ID Application certificate, 40 characters, capitals>
TEAM=<team id>
KEYCHAIN=<full path of the separate .keychain-db file>
NOTARY_PROFILE=<name given to notarytool store-credentials>
```

Sign from a fresh clone of the tag, in a terminal, with coding agents and other programs closed:

```sh
git clone --branch v<version> https://github.com/wo1fi3ms/disk-usage-app.git signing
cd signing
scripts/sign-release.sh v<version>
```

The script, in this order:

1. checks that this copy is unchanged, at the commit the tag has on GitHub, and that the commit is on `main`;
2. downloads the unsigned archive from the draft and verifies the attestation for repository, workflow, tag and commit;
3. shows what changed since the last commit signed on this Mac (recorded next to the settings file; the whole source the first time) and goes on only when the tag is typed as confirmation that **all of it** was read;
4. opens the keychain. `security` asks for the password itself; the script never sees it. The keychain is on the search list, which `codesign` needs, only while it is open (until step 6);
5. signs nested code first, then the app, with the hardened runtime and a secure timestamp;
6. sends the app to Apple, waits, reads the log and locks the keychain;
7. staples the ticket, packs the app again, and checks that archive: signature, team, version, ticket, Gatekeeper, and that it equals the attested build;
8. adds it to the draft and prints its SHA-256.

When macOS asks whether `codesign` may use the key, choose **Allow**, never **Always Allow**. The keychain is locked on every way out: success, error, Ctrl+C, a closed window. Only a killed process or a crash gets past that, so the keychain should also be set to lock itself (`security set-keychain-settings -l -u -t 1200`).

The script never publishes. Compare the SHA-256 with the one on the release page, then publish there.

### Homebrew

The cask changes only for a published release with a stable version, and only after the signature, the team (repository variable `SIGNING_TEAM_ID`), the version and the stapled ticket were checked on the file users will download. The cask file itself has to be in the tap already; the workflow changes its `version` and `sha256` lines and nothing else. Run by hand with `dry_run` on, it does everything but push, and accepts a pre-release too.

### What this does not protect against

A process that runs as the maintainer on the same Mac can change files, imitate prompts or use the maintainer's GitHub login, also to write to the tap directly. A separate keychain, a password for every release and a closed set of programs make that harder. They do not rule it out.
