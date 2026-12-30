#!/usr/bin/env python3
"""Sürüm bilgisini `Config/App.xcconfig` dosyasından okur ve etiketi denetler.
Reads the release facts from `Config/App.xcconfig` and checks a tag.

Ad, paket kimliği, kısa ad, deponun sahibi ve sürüm yalnızca o dosyada durur.
Çıktı `anahtar=değer` satırlarıdır; iş akışı ve betikler aynı çıktıyı okur. Kısa
ad deponun, arşivlerin ve cask'ın adıdır. Sahip ile kısa ad, uygulamanın
güncelleme denetiminde sorduğu depodur.
The name, bundle identifier, slug, owner of the repository and version live only
in that file. The output is `key=value` lines, read by the workflows and the
scripts alike. The slug is the name of the repository, of the archives and of the
cask. Owner and slug are the repository the update check of the app asks.

    release_info.py                                    facts for the version in the file
    release_info.py --tag v1.2.3 --repository owner/slug --main <ref>
                                                       also checks the tag and its commit
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path

CONFIG = "Config/App.xcconfig"
NUMBER = r"(?:0|[1-9][0-9]*)"
VERSION = re.compile(rf"{NUMBER}\.{NUMBER}\.{NUMBER}")
TAG = re.compile(rf"v({VERSION.pattern})(-rc\.[1-9][0-9]*)?")

# Değerler dosya adlarına ve kabuk komutlarına girer; bu yüzden dar tutulur
# The values end up in file names and shell commands, so they are kept narrow
SETTINGS = {
    "name": ("PRODUCT_NAME", re.compile(r"[A-Za-z0-9]+")),
    "bundle_id": ("PRODUCT_BUNDLE_IDENTIFIER", re.compile(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")),
    "slug": ("RELEASE_SLUG", re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")),
    "owner": ("RELEASE_OWNER", re.compile(r"[A-Za-z0-9](?:-?[A-Za-z0-9])*")),
    "app_version": ("MARKETING_VERSION", VERSION),
    "minimum_system": ("MACOSX_DEPLOYMENT_TARGET", re.compile(r"[0-9]+\.[0-9]+")),
}


class ReleaseError(Exception):
    """Sürüm bu hâliyle çıkarılamaz / The release cannot be made as it stands"""


def read_settings(text):
    values = {}
    for line in text.splitlines():
        key, equals, value = line.split("//", 1)[0].partition("=")
        if equals:
            if key.strip() in values:
                raise ReleaseError(f"{CONFIG}: {key.strip()} is set twice")
            values[key.strip()] = value.strip()
    facts = {}
    for name, (key, pattern) in SETTINGS.items():
        value = values.get(key, "")
        if not pattern.fullmatch(value):
            raise ReleaseError(f"{CONFIG}: {key} is missing or not valid")
        facts[name] = value
    return facts


def release_facts(facts, tag=None):
    """Arşiv adlarını ve ön sürüm bilgisini ekler; etiket verildiyse denetler.
    Adds the archive names and the pre-release state; checks the tag if given."""
    tag = tag or f"v{facts['app_version']}"
    match = TAG.fullmatch(tag)
    if not match:
        raise ReleaseError("the tag must look like v1.2.3 or v1.2.3-rc.1")
    if match.group(1) != facts["app_version"]:
        raise ReleaseError(f"tag {tag} does not match the app version {facts['app_version']}")
    version = tag[1:]
    return {
        **facts,
        "tag": tag,
        "version": version,
        "prerelease": "true" if match.group(2) else "false",
        "unsigned_archive": f"{facts['slug']}-{version}-unsigned.zip",
        "signed_archive": f"{facts['slug']}-{version}.zip",
    }


def git(root, *arguments):
    return subprocess.run(["git", "-C", str(root), *arguments], capture_output=True, text=True)


def check_commit(root, tag, main):
    """Çalışma kopyası etiketin commit'inde, o commit de `main`'de olmalı.
    The checkout must be at the tag's commit, and that commit must be on `main`."""
    head = git(root, "rev-parse", "--verify", "HEAD^{commit}")
    tagged = git(root, "rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}")
    if head.returncode or tagged.returncode:
        raise ReleaseError(f"tag {tag} is not in this checkout")
    if head.stdout != tagged.stdout:
        raise ReleaseError(f"the checkout is not at the commit of tag {tag}")
    if git(root, "rev-parse", "--verify", f"{main}^{{commit}}").returncode:
        raise ReleaseError("the main branch is not in this checkout")
    if git(root, "merge-base", "--is-ancestor", "HEAD", main).returncode:
        raise ReleaseError(f"the commit of tag {tag} is not on the main branch")


def check_repository(facts, repository):
    """Yayınlanan uygulama güncellemeyi bu adreste arar; başka bir depodan sürüm çıkarılmaz.
    A released app looks for updates at this address; no release is made from another one."""
    owner, _, name = repository.partition("/")
    if name != facts["slug"]:
        raise ReleaseError(f"{CONFIG}: RELEASE_SLUG must be the name of the repository")
    if owner != facts["owner"]:
        raise ReleaseError(f"{CONFIG}: RELEASE_OWNER must be the owner of the repository")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    parser.add_argument("--tag")
    parser.add_argument("--repository", help="owner/name, as in the settings file")
    parser.add_argument("--main", help="git ref of the main branch; checks the commit")
    options = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    try:
        facts = read_settings((root / CONFIG).read_text(encoding="utf-8"))
        facts = release_facts(facts, options.tag)
        if options.repository:
            check_repository(facts, options.repository)
        if options.main:
            check_commit(root, facts["tag"], options.main)
    except ReleaseError as error:
        sys.exit(f"release check failed: {error}")
    for key, value in facts.items():
        print(f"{key}={value}")


if __name__ == "__main__":
    main()
