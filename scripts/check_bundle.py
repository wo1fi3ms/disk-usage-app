#!/usr/bin/env python3
"""Derlenen uygulamada tam olarak beklenen dosyaların bulunduğunu denetler.
Checks that the built app holds exactly the files it should.

    check_bundle.py <app>              as built
    check_bundle.py --stapled <app>    signed; may hold Apple's ticket, which `stapler` checks

Pakette root haklarıyla çalışan bir program vardır. Beklenmeyen tek bir dosya, fazladan
bir program ya da launchd listesindeki bir fark bu yüzden sürümü durdurur. Bütün adlar
`Config/App.xcconfig` dosyasındaki ad ve kimlikten türer; biri ayrışırsa denetim kalır.
The bundle holds a program that runs with root's rights. A single unexpected file, an
extra program or a difference in the launchd list therefore stops the release. Every name
is derived from the name and the identifier in `Config/App.xcconfig`; if one drifts, the
check fails.
"""

import argparse
import plistlib
import re
import stat
import subprocess
import sys
from pathlib import Path

# `python3 -I` bu klasörü aramaz; önbellek dosyası da etiketin temiz kopyasını bozardı
# `python3 -I` does not search this folder; a cache file would also spoil the clean copy of the tag
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))

import release_info

HELPER_SUFFIX = ".helper"
LANGUAGES = ("en", "tr")
# Yardımcının bağlanabileceği kitaplıklar: arayüz yok, kayıt kodu yok
# The libraries the helper may link: no interface, no code that registers
HELPER_LIBRARIES = re.compile(
    r"/usr/lib/|/System/Library/Frameworks/(?:Foundation|CoreFoundation|Security)\.framework/"
)
TOOL_TIME = 60


TICKET = "Contents/CodeResources"


def expected_files(facts, stapled=False):
    """Yol ve çalıştırılabilir olup olmadığı / The path, and whether it can be run"""
    files = {
        "Contents/Info.plist": False,
        "Contents/PkgInfo": False,
        f"Contents/MacOS/{facts['name']}": True,
        f"Contents/MacOS/{facts['name']}Helper": True,
        f"Contents/Library/LaunchDaemons/{facts['bundle_id']}{HELPER_SUFFIX}.plist": False,
        "Contents/_CodeSignature/CodeResources": False,
    }
    for language in LANGUAGES:
        for kind in ("strings", "stringsdict"):
            files[f"Contents/Resources/{language}.lproj/Localizable.{kind}"] = False
    if stapled:
        files[TICKET] = False
    return files


def expected_list(facts):
    """Bütün launchd listesi: fazladan bir anahtar, örneğin `KeepAlive`, da farktır
    The whole launchd list: an extra key such as `KeepAlive` is a difference, too"""
    label = facts["bundle_id"] + HELPER_SUFFIX
    return {
        "AssociatedBundleIdentifiers": facts["bundle_id"],
        "BundleProgram": f"Contents/MacOS/{facts['name']}Helper",
        "Label": label,
        "MachServices": {label: True},
        "ProcessType": "Interactive",
    }


def file_problems(app, facts, stapled=False):
    expected = expected_files(facts, stapled)
    folders = {str(parent) for path in expected for parent in Path(path).parents} - {"."}
    found = set()
    for path in sorted(app.rglob("*")):
        name = str(path.relative_to(app))
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            if name not in folders:
                yield f"unexpected folder: {name!r}"
        elif not stat.S_ISREG(mode):
            yield f"not a regular file: {name!r}"
        elif name not in expected:
            yield f"unexpected file: {name!r}"
        else:
            found.add(name)
            if bool(mode & 0o111) != expected[name]:
                yield f"{'not ' if expected[name] else ''}executable: {name}"
        # Başkaları yazamaz; setuid, setgid yok / Others cannot write; no setuid, no setgid
        if not stat.S_ISLNK(mode) and mode & 0o7022:
            yield f"unexpected permissions {stat.S_IMODE(mode):o}: {name!r}"
    # Biletin kendisini `stapler` arar / The ticket itself is looked for by `stapler`
    for name in sorted(set(expected) - found - {TICKET}):
        yield f"missing file: {name}"


def list_problems(app, facts):
    label = facts["bundle_id"] + HELPER_SUFFIX
    path = app / f"Contents/Library/LaunchDaemons/{label}.plist"
    if path.is_file() and not path.is_symlink():
        try:
            values = plistlib.loads(path.read_bytes())
        except Exception:
            values = None
        if values != expected_list(facts):
            yield "the launchd list is not the expected one"


def output(*command):
    result = subprocess.run(command, capture_output=True, text=True, timeout=TOOL_TIME)
    if result.returncode:
        raise release_info.ReleaseError(f"{command[0]} failed: {result.stderr.strip()}")
    return result


def code_problems(app, facts):
    helper = app / f"Contents/MacOS/{facts['name']}Helper"
    for code, identifier in (
        (app, facts["bundle_id"]), (helper, facts["bundle_id"] + HELPER_SUFFIX)
    ):
        shown = "the app" if code == app else "the helper"
        details = output("codesign", "--display", "--verbose=2", str(code)).stderr
        if re.findall(r"^Identifier=(.*)$", details, re.MULTILINE) != [identifier]:
            yield f"{shown} is signed with another identifier than {identifier}"
        if output("codesign", "--display", "--entitlements", "-", "--xml", str(code)).stdout:
            yield f"unexpected entitlements: {shown}"
    # Bağlanan kitaplıklar girintili satırlardadır / The linked libraries are on the indented lines
    for line in sorted(set(output("otool", "-L", str(helper)).stdout.splitlines())):
        if line.startswith("\t") and not HELPER_LIBRARIES.match(line.strip()):
            yield f"the helper links {line.split()[0]}"


def problems(app, facts, stapled=False):
    found = [*file_problems(app, facts, stapled), *list_problems(app, facts)]
    # Araçlar yalnızca beklenen dosyalara bakar / The tools only look at files that are expected
    return found or list(code_problems(app, facts))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    parser.add_argument("--stapled", action="store_true")
    parser.add_argument("app", type=Path)
    options = parser.parse_args()
    settings = Path(__file__).resolve().parent.parent / release_info.CONFIG
    try:
        if options.app.is_symlink() or not options.app.is_dir():
            raise release_info.ReleaseError("there is no app")
        facts = release_info.read_settings(settings.read_text(encoding="utf-8"))
        found = problems(options.app, facts, options.stapled)
    except (release_info.ReleaseError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"bundle check failed: {error}")
    for problem in found:
        print(f"bundle refused: {problem}", file=sys.stderr)
    if found:
        sys.exit(1)
    print(f"bundle: ok ({len(expected_files(facts, options.stapled))} files)")


if __name__ == "__main__":
    main()
