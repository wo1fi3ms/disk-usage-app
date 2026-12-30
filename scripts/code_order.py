#!/usr/bin/env python3
"""Uygulamadaki kodu imzalama sırasıyla listeler: önce en içteki, en son uygulama.
Lists the code in an app in signing order: the innermost first, the app last.

Yollar NUL ile ayrılır. Bir paketin ana ikilisi ayrıca yazılmaz, çünkü paketle
birlikte imzalanır. Framework'ler ve paketin dışına çıkan bağlar reddedilir:
bugün yoklar ve sessizce yanlış imzalanmamalılar.
Paths are separated by NUL. The main executable of a bundle is not listed on its
own, because it is signed with the bundle. Frameworks and links that leave the
bundle are refused: there are none today, and they must not be signed wrongly in
silence.
"""

import os
import plistlib
import sys
from pathlib import Path

# İnce ve evrensel Mach-O'nun ilk dört baytı / The first four bytes of thin and universal Mach-O
MACH_O = {
    bytes.fromhex(magic)
    for magic in ("feedface", "feedfacf", "cefaedfe", "cffaedfe", "cafebabe", "cafebabf")
}


class BundleError(Exception):
    pass


def is_mach_o(path):
    with path.open("rb") as file:
        return file.read(4) in MACH_O


def code_in(app):
    app = Path(app)
    inside = app.resolve()
    if app.is_symlink() or not (app / "Contents/Info.plist").is_file():
        raise BundleError(f"not an app: {app.name}")
    bundles, files, main_executables = [], [], set()
    for folder, folder_names, file_names in os.walk(app):
        folder = Path(folder)
        for name in folder_names + file_names:
            path = folder / name
            if path.is_symlink():
                if inside not in path.resolve().parents:
                    raise BundleError(f"link that leaves the app: {path.relative_to(app)}")
            elif path.suffix == ".framework":
                raise BundleError(f"frameworks are not supported: {path.relative_to(app)}")
            elif path.is_file() and is_mach_o(path):
                files.append(path)
        information = folder / "Contents/Info.plist"
        if information.is_file():
            bundles.append(folder)
            executable = plistlib.loads(information.read_bytes()).get("CFBundleExecutable")
            if executable:
                main_executables.add(folder / "Contents/MacOS" / executable)
    code = bundles + [path for path in files if path not in main_executables]
    return sorted(code, key=lambda path: (-len(path.parts), str(path)))


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: code_order.py <app>")
    try:
        code = code_in(sys.argv[1])
    except BundleError as error:
        sys.exit(f"code order failed: {error}")
    sys.stdout.buffer.write(b"".join(os.fsencode(path) + b"\0" for path in code))


if __name__ == "__main__":
    main()
