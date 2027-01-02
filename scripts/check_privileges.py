#!/usr/bin/env python3
"""Yönetici yetkisine dokunan çağrıların yalnızca kendi dosyalarında durduğunu denetler.
Checks that calls which touch administrator rights stay in the files made for them.

Testler, betikler ve araçlar launchd işi kaydetmez, hak istemez ve yönetici, Touch ID
ya da anahtar zinciri penceresi açmaz. Gerçek hizmetler küçük dosyalarda, protokollerin
arkasında durur; testler onların yerine kendilerininkini koyar. Bütün satırı yorum olan
satırlar ve belgeler sayılmaz.
Tests, scripts and tools register no launchd job, ask for no right and raise no
administrator, Touch ID or keychain dialog. The real services live in small files behind
protocols; tests put stand-ins in their place. Lines that are comments as a whole, and
documents, do not count.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))

import check_personal_data

SOURCES = "Packages/Core/Sources"
TICKET = f"{SOURCES}/AdminScanClient/ConfirmationTicket.swift"
CLIENT = f"{SOURCES}/AdminScanClient/HelperClient.swift"
REGISTRATION = f"{SOURCES}/AdminScanClient/HelperRegistration.swift"
DAEMON = f"{SOURCES}/AdminScanClient/SystemDaemon.swift"
AUTHORIZATION = f"{SOURCES}/AdminScanHelper/SystemAuthorization.swift"
PROCESS = f"{SOURCES}/AdminScanHelper/HelperProcess.swift"
MAIN = "Helper/main.swift"

# Ne yaptığı, kalıbı, durabileceği dosyalar / What it does, its pattern, the files it may be in
RULES = [
    ("registers a launchd job", r"\bSM(?:AppService|Job\w+|LoginItem\w*)\b", {DAEMON}),
    (
        "can raise an administrator dialog",
        r"\b(?:AuthorizationCopy\w*|AuthorizationExecute\w*|SFAuthorization\w*)\b",
        {AUTHORIZATION},
    ),
    (
        "uses the authorization service",
        r"\b(?:AuthorizationCreate\w*|AuthorizationMakeExternalForm|AuthorizationRightGet)\b",
        {AUTHORIZATION, TICKET},
    ),
    ("changes the authorization database", r"\bAuthorizationRight(?:Set|Remove)\b|\bauthorizationdb\b", set()),
    ("asks for Touch ID or a password", r"\bLAContext\b|\bLocalAuthentication\b", set()),
    ("reaches a launchd service", r"\bmachServiceName\b", {CLIENT, PROCESS}),
    (
        "runs something as administrator",
        r"\bsudo\b|\blaunchctl\b|\bosascript\b|\bNSAppleScript\b|\bOSAScript\b|with administrator privileges",
        set(),
    ),
    ("uses the real authorization service", r"\bSystemAuthorization\s*\(", {PROCESS}),
    ("makes a real authorization object", r"\bSystemTicket\s*\(", {CLIENT}),
    ("uses the real registration", r"\bSystemDaemon\s*\(", {REGISTRATION}),
    ("runs the helper process", r"\bHelperProcess\s*\.\s*run\b", {MAIN}),
    # Henüz hiçbir ekran kullanmaz / No screen uses these yet
    ("uses the real helper", r"\bHelper(?:Client|Registration)\s*\(\s*\)", set()),
]
COMPILED = [(name, re.compile(pattern), files) for name, pattern, files in RULES]

SELF = "scripts/check_privileges.py"
COMMENT = {
    ".swift": "//", ".c": "//", ".h": "//", ".xcconfig": "//",
    ".py": "#", ".sh": "#", ".yml": "#", "": "#",
}


def findings_in(name, text):
    comment = COMMENT.get(Path(name).suffix)
    for number, line in enumerate(text.splitlines(), 1):
        if comment and line.lstrip().startswith(comment):
            continue
        for rule, pattern, files in COMPILED:
            if name not in files and pattern.search(line):
                yield f"{name}:{number}: {rule}"


def scan(root):
    findings, count = [], 0
    for name in check_personal_data.repository_files(root):
        if name == SELF or name.startswith("docs/") or name.endswith(".md"):
            continue
        data = check_personal_data.read(root / name)
        if data is None:
            continue
        count += 1
        findings += findings_in(name, data.decode("utf-8", "replace"))
    return count, findings


def main():
    root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent
    count, findings = scan(root)
    for finding in findings:
        print(finding)
    if findings or not count:
        sys.exit(f"privileges: {len(findings)} findings in {count} files")
    print(f"privileges: ok ({count} files)")


if __name__ == "__main__":
    main()
