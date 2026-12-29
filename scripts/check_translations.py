#!/usr/bin/env python3
"""Metin kataloglarında eksik Türkçe ya da İngilizce çeviri arar.
Finds missing Turkish or English translations in string catalogs.

--stringsdata verilirse koddan çıkan anahtarlar önce kataloğun geçici bir
kopyasına eklenir; böylece kataloğa hiç girmemiş metin de yakalanır.
With --stringsdata, keys extracted from the code are first added to a
temporary copy of the catalog, so text that never reached it is caught too.
"""

import argparse
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

LANGUAGES = ("en", "tr")


def string_units(node):
    """Bir yerelleştirmenin bütün stringUnit'lerini verir (çoğul ve cihaz dalları dahil).
    Yields every stringUnit of a localization (plural and device branches included)."""
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "stringUnit":
                yield value
            else:
                yield from string_units(value)


def missing_translations(catalog):
    problems = []
    for key, entry in catalog.get("strings", {}).items():
        if entry.get("shouldTranslate") is False:
            continue
        for language in LANGUAGES:
            localization = entry.get("localizations", {}).get(language, {})
            units = list(string_units(localization))
            if not units or any(
                unit.get("state") != "translated" or not unit.get("value", "").strip()
                for unit in units
            ):
                problems.append(f"{language}: {key!r}")
    return problems


def synced_copy(catalog_path, stringsdata, directory):
    copy = Path(directory) / catalog_path.name
    shutil.copy(catalog_path, copy)
    command = ["xcrun", "xcstringstool", "sync", str(copy)]
    for path in stringsdata:
        command += ["--stringsdata", str(path)]
    subprocess.run(command, check=True)
    return copy


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("catalogs", nargs="+", type=Path)
    parser.add_argument(
        "--stringsdata",
        type=Path,
        help="build directory holding the compiler's .stringsdata files",
    )
    arguments = parser.parse_args()

    stringsdata = []
    if arguments.stringsdata:
        stringsdata = sorted(arguments.stringsdata.rglob("*.stringsdata"))
        if not stringsdata:
            sys.exit(f"no .stringsdata files under {arguments.stringsdata}; build first")

    failed = False
    with tempfile.TemporaryDirectory() as directory:
        for catalog_path in arguments.catalogs:
            checked = catalog_path
            if stringsdata:
                checked = synced_copy(catalog_path, stringsdata, directory)
            catalog = json.loads(checked.read_text(encoding="utf-8"))
            for problem in missing_translations(catalog):
                print(f"{catalog_path}: missing translation, {problem}")
                failed = True
    if failed:
        sys.exit(1)
    print("translations: ok")


if __name__ == "__main__":
    main()
