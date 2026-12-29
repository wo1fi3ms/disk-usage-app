#!/usr/bin/env python3
"""Depoya girmemesi gereken kişisel veri ve sırları arar.
Looks for personal data and secrets that must not enter the repository.

İzlenen ve yok sayılmayan izlenmeyen dosyalar taranır. Betik herkese açıktır:
gerçek ad, kullanıcı adı ya da kurum içermez. Ek özel kalıplar, varsa,
izlenmeyen `.personal-data-patterns` dosyasından okunur (satır başına bir
düzenli ifade); bu worktree'de yoksa ana kopyadaki kullanılır. Bulunan metin
yazdırılmaz; yalnızca yer ve kural adı yazılır. IPv6'da yalnızca yerel
adres önekleri (fd..:, fe80:) aranır. Commit geçmişi ve iletileri taranmaz.
Tracked files and untracked files that are not ignored are scanned. The script
is public, so it holds no real name, user name or company. Extra private
patterns are read, when present, from the untracked `.personal-data-patterns`
file (one regular expression per line), taken from the main checkout when this
worktree has none. Matched text is never printed, only the location and the rule
name. For IPv6 only local address prefixes (fd..:, fe80:) are searched. Commit
history and commit messages are not scanned.
"""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

PRIVATE_PATTERNS_FILE = ".personal-data-patterns"

ALLOWED_EMAIL = re.compile(
    r"(@users\.noreply\.github\.com|^noreply@github\.com|^git@github\.com"
    r"|@[23]x\.(png|jpg|pdf))$",
    re.IGNORECASE,
)

OCTET = r"(?:25[0-5]|2[0-4]\d|1?\d?\d)"

RULES = {
    "e-mail address": re.compile(
        r"[A-Za-z0-9._%+-]+@(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}"
    ),
    # Eğik çizgiler kaçışlı olabilir, kullanıcı adında ASCII dışı harf olabilir
    # Slashes may be escaped, and a user name may hold non-ASCII letters
    "home directory path": re.compile(
        r"(?:/Users\\?/(?!Shared\b)|/home\\?/(?!runner\b)|[A-Za-z]:\\{1,2}Users\\{1,2})[\w.-]+"
    ),
    "private IP address": re.compile(
        rf"(?<![\d.])(?:10\.{OCTET}|192\.168|172\.(?:1[6-9]|2\d|3[01])"
        rf"|169\.254|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.{OCTET}\.{OCTET}(?!\.?\d)"
    ),
    "private IPv6 address": re.compile(
        r"(?i)(?<![\w:])(?:fd[0-9a-f]{2}|fe80):(?:[0-9a-f]{0,4}:){1,6}[0-9a-f]{0,4}(?![\w:])"
    ),
    "private key block": re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY"),
    "access token": re.compile(
        r"\b(?:(?:AKIA|ASIA)[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}"
        r"|sk-[A-Za-z0-9_-]{20,}|sk_live_[A-Za-z0-9]{16,}|glpat-[A-Za-z0-9_-]{20,}"
        r"|npm_[A-Za-z0-9]{36}|AIza[0-9A-Za-z_-]{35}|(?:xox[abprs]|xapp)-[A-Za-z0-9-]{10,}"
        r"|eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,})"
    ),
    "app-specific password": re.compile(r"--password[ =][\"']?(?:[a-z]{4}-){3}[a-z]{4}\b"),
    # Swift'te tür bildirimi araya girebilir / A Swift type annotation may sit in between
    "assigned secret": re.compile(
        r"(?i)(?:password|passwd|secret|token|api[_-]?key)[\w-]*[\"']?\s*(?::\s*\w+\??\s*)?"
        r"[:=]\s*[\"'](?![$<{])[^\"']{8,}[\"']"
    ),
    # Uluslararası biçimdeki Türkiye numarası / A Turkish number in international form
    "phone number": re.compile(
        r"(?<![\w+])\+90[\s.-]?\(?\d{3}\)?[\s.-]?\d{3}[\s.-]?\d{2}[\s.-]?\d{2}(?!\d)"
    ),
    # Sağlama basamakları is_allowed içinde denetlenir / The check digits are tested in is_allowed
    "national identity number": re.compile(r"(?<![\w.])[1-9]\d{10}(?!\w|\.\d)"),
    "signing identity": re.compile(
        r"(?:Developer ID (?:Application|Installer)|Apple Development|Apple Distribution"
        r"|Mac Developer|iPhone Developer|iPhone Distribution"
        r"|3rd Party Mac Developer [A-Za-z]+): \S"
    ),
    # Ayar koşullu olabilir: [sdk=...] / The setting may be conditional: [sdk=...]
    "signing team id": re.compile(
        r"(?:DEVELOPMENT_TEAM(?:\[[^\]]*\])*|DevelopmentTeam|team[Ii][Dd]|TEAM_ID|team-id)"
        r"[\"']?(?:\s*[:=]\s*|\s+)[\"']?[A-Z0-9]{10}\b"
    ),
}

# Tırnaksız atama yalnızca ayar dosyalarında aranır; kodda yanlış alarm verir
# Unquoted assignments are searched in settings files only; in code they misfire
UNQUOTED_SECRET = re.compile(
    r"(?i)^\s*(?:-\s+)?[\"']?(?:export\s+)?[\w.-]*(?:password|passwd|secret|token|api[_-]?key)[\w.-]*"
    r"\s*[:=]\s*[^\s\"'$<{#]{8,}[\"']?(?:\s+#.*)?\s*$"
)
SETTINGS_SUFFIXES = {".env", ".yml", ".yaml", ".sh", ".xcconfig", ".ini", ".cfg", ".properties"}

SECRET_WORD = r"(?:password|passwd|secret|token|api[_-]?key)"
TEAM_KEY = r"(?:teamID|teamId|com\.apple\.developer\.team-identifier)"

# Birden çok satıra yayılabilen kalıplar / Patterns that may span lines
MULTILINE_RULES = [
    ("signing team id", re.compile(rf"<key>{TEAM_KEY}</key>\s*<string>[A-Z0-9]{{10}}</string>")),
    # Argüman listesi / Argument list
    ("signing team id", re.compile(r"[\"']--team-id[\"']\s*,\s*[\"'][A-Z0-9]{10}[\"']")),
    (
        "assigned secret",
        re.compile(rf"(?i)[\"']--{SECRET_WORD}[\"']\s*,\s*[\"'](?![$<{{-])[^\"'\n]{{8,}}[\"']"),
    ),
    # plist anahtarı ve değeri / A plist key and its value
    (
        "assigned secret",
        re.compile(rf"(?i)<key>[^<]*{SECRET_WORD}[^<]*</key>\s*<string>(?![$<{{])[^<]{{8,}}</string>"),
    ),
    # Xcode şemasındaki ortam değişkeni / An environment variable in an Xcode scheme
    (
        "assigned secret",
        re.compile(
            rf"(?i)\bkey\s*=\s*\"[^\"]*{SECRET_WORD}[^\"]*\"\s+value\s*=\s*\"(?![$<{{])[^\"]{{8,}}\""
        ),
    ),
]

FORBIDDEN_SUFFIXES = {
    ".p8",
    ".p12",
    ".pfx",
    ".pem",
    ".key",
    ".cer",
    ".keychain",
    ".keychain-db",
    ".mobileprovision",
    ".provisionprofile",
}
FORBIDDEN_NAMES = {".env", "id_rsa", "id_ed25519"}


def git(root, *arguments):
    return subprocess.run(
        ["git", "-C", str(root), *arguments], check=True, capture_output=True
    ).stdout


def repository_files(root):
    output = git(root, "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    return sorted(set(filter(None, output.decode("utf-8", "surrogateescape").split("\0"))))


def private_patterns_path(root):
    """Dosya izlenmediği için yeni worktree'de bulunmaz; ana kopyaya bakılır.
    The file is untracked, so a new worktree lacks it; the main checkout is tried."""
    path = root / PRIVATE_PATTERNS_FILE
    if path.is_file():
        return path
    common = git(root, "rev-parse", "--path-format=absolute", "--git-common-dir")
    return Path(os.fsdecode(common.rstrip(b"\n"))).parent / PRIVATE_PATTERNS_FILE


def private_rules(path):
    if not path.is_file():
        return {}
    rules = {}
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = line.strip()
        if line and not line.startswith("#"):
            rules[f"private pattern {number}"] = re.compile(line, re.IGNORECASE)
    return rules


def is_identity_number(digits):
    """T.C. kimlik numarasının iki sağlama basamağını denetler.
    Tests the two check digits of a Turkish identity number."""
    d = [int(c) for c in digits]
    tenth = (sum(d[0:9:2]) * 7 - sum(d[1:8:2])) % 10
    return d[9] == tenth and d[10] == sum(d[:10]) % 10


def is_allowed(rule, match):
    if rule == "e-mail address":
        return bool(ALLOWED_EMAIL.search(match.group()))
    if rule == "national identity number":
        return not is_identity_number(match.group())
    return False


def findings_in(text, rules):
    for number, line in enumerate(text.splitlines(), 1):
        for name, pattern in rules.items():
            if any(not is_allowed(name, match) for match in pattern.finditer(line)):
                yield number, name


def display_name(name, rules):
    """Dosya adını günlüğe güvenle yazılacak hale getirir.
    Makes a file name safe to print in a log."""
    for rule, pattern in rules.items():
        name = pattern.sub(lambda m: m.group() if is_allowed(rule, m) else "***", name)
    return name.encode("unicode_escape").decode("ascii")


def decodings(data):
    """Dosyanın olası okunuşları. NUL ayraç olarak kalır; UTF-16 ayrıca denenir.
    Possible readings of a file. NUL stays a separator; UTF-16 is tried as well."""
    texts = [data.decode("utf-8", "replace")]
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        texts.append(data.decode("utf-16", "replace"))
    elif b"\0" in data:
        texts += [data.decode(codec, "replace") for codec in ("utf-16-le", "utf-16-be")]
    return texts


def findings_in_content(data, rules):
    findings = []
    for text in decodings(data):
        findings += findings_in(text, rules)
        for rule, pattern in MULTILINE_RULES:
            for match in pattern.finditer(text):
                findings.append((text.count("\n", 0, match.start()) + 1, rule))
    return sorted(set(findings))


def read(path):
    """Dosyanın baytlarını verir; okunamıyorsa None.
    Returns the bytes of a file, or None when it cannot be read."""
    try:
        if path.is_symlink():
            return os.readlink(path).encode("utf-8", "surrogateescape")
        return path.read_bytes()
    except OSError:
        return None


def scan(root):
    """(okunan dosya sayısı, atlananlar, özel kalıp sayısı, bulgular) döndürür.
    Returns (files read, skipped files, private pattern count, findings)."""
    private = private_rules(private_patterns_path(root))
    rules = {**RULES, **private}
    findings = []
    skipped = []
    count = 0
    if git(root, "ls-files", "--", PRIVATE_PATTERNS_FILE):
        findings.append(f"{PRIVATE_PATTERNS_FILE}: must not be tracked")
    for name in repository_files(root):
        if name == PRIVATE_PATTERNS_FILE:
            continue
        path = root / name
        shown = display_name(name, rules)
        data = read(path)
        suffix = path.suffix.lower()
        if suffix in FORBIDDEN_SUFFIXES or path.name in FORBIDDEN_NAMES:
            findings.append(f"{shown}: key or certificate file")
        for _, rule in findings_in(name, rules):
            findings.append(f"{shown}: {rule} in the file name")
        if data is None:
            skipped.append(shown)
            continue
        count += 1
        file_rules = rules
        if suffix in SETTINGS_SUFFIXES or path.name.startswith(".env"):
            file_rules = {**rules, "unquoted secret": UNQUOTED_SECRET}
        for number, rule in findings_in_content(data, file_rules):
            findings.append(f"{shown}:{number}: {rule}")
    return count, skipped, len(private), findings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", nargs="?", type=Path, default=Path(__file__).parent.parent)
    root = parser.parse_args().root.resolve()
    count, skipped, private_count, findings = scan(root)
    print(f"private patterns: {private_count}")
    for name in skipped:
        print(f"skipped (not readable): {name}")
    for finding in findings:
        print(finding)
    if findings:
        sys.exit(f"personal data check failed: {len(findings)} finding(s)")
    if count == 0:
        sys.exit("personal data check failed: no file was read")
    print(f"personal data: ok ({count} files)")


if __name__ == "__main__":
    main()
