"""İmzalama betiğinin testleri. `security`, `codesign`, `xcrun`, `spctl` ve `gh` sahtedir; gerçek
kimlik, anahtar zinciri ve ağ kullanılmaz. Sahte `codesign` kimlik yerine ad hoc imza atar.
Tests of the signing script. `security`, `codesign`, `xcrun`, `spctl` and `gh` are stand-ins; no real
identity, keychain or network is used. The stand-in `codesign` signs ad hoc in place of the identity.
"""

import os
import plistlib
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import termios
import time
import unittest
from contextlib import contextmanager, suppress
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TAG = "v1.2.3"
SHA1 = "AB" * 20
TEAM = "ABCDE" + "12345"
REPOSITORY = "wo1fi3ms/sample-app"
UNSIGNED = "sample-app-1.2.3-unsigned.zip"
SIGNED = "sample-app-1.2.3.zip"
# Yalnızca takılan bir betiği durdurur; geçen bir koşu bunu beklemez. Yüklü bir makinede de yetmelidir.
# Only stops a script that hangs; a passing run never waits for it. It must be enough on a loaded machine too.
LIMIT = 300
SETTINGS = """PRODUCT_NAME = Sample
RELEASE_SLUG = sample-app
RELEASE_OWNER = wo1fi3ms
PRODUCT_BUNDLE_IDENTIFIER = org.example.sample
MARKETING_VERSION = 1.2.3
MACOSX_DEPLOYMENT_TARGET = 15.0
"""

# Her sahte araç çağrısını yazar; davranışı `state` klasöründeki dosyalar değiştirir
# Every stand-in records its call; files in the `state` folder change what it does
# Takılan araçlar test durumu silince biter; üst sınır yalnızca testin kendisi öldürülürse işler. `waiting` dosyasına
# süreç numarasını kabuğun kendisi yazar, çünkü o anda koşan bir alt süreç Ctrl+C'yi yutabilirdi
# Hanging tools end when the test removes the state; the upper bound only matters if the test itself is killed. The
# shell itself writes its process id to `waiting`, because a child process running then could swallow the Ctrl+C
# Takılan `notarytool` HUP'ı yok sayar; yoksa uçbirim kapanırken ölür ve betiğin onu durdurduğu sınanmazdı
# The hanging `notarytool` ignores HUP; else the closing terminal would end it, and nothing would show that the
# script stops it
PREFIX = f"""#!/bin/bash
hang_seconds={4 * LIMIT}
""" + """
here=$(dirname "$0"); state="$here/state"
printf '%s %s\\n' "$(basename "$0")" "$*" >> "$here/calls"
is() { [ -e "$state/$1" ]; }
hang_while() {
    trap '' HUP
    echo $$ > "$state/waiting"
    for ((second = 0; second < hang_seconds; second++)); do is "$1" || break; sleep 1; done
    exit 1
}
"""
STAND_INS = {
    "security": """
if [ "$1" = unlock-keychain ]; then
    if is hang-unlock; then echo $$ > "$state/waiting"; read -r _ < /dev/tty; exit 1; fi
    ! is no-unlock
elif [ "$1" = lock-keychain ]; then
    ! { is no-lock && grep -q unlock-keychain "$here/calls"; }
elif [ "$*" = "list-keychains -d user" ]; then
    cat "$state/search-list"
elif [ "$1 $2 $3 $4" = "list-keychains -d user -s" ]; then
    shift 4; printf '    "%s"\n' "$@" > "$state/search-list"
else
    exit 9
fi
""",
    "codesign": """
arguments=(); signing=no
while [ $# -gt 0 ]; do
    case "$1" in
        --sign) arguments+=(--sign -); [ "$2" = - ] || signing=yes; shift ;;
        --keychain) shift ;;
        --timestamp) ;;
        --test-requirement=*) ! is other-team || exit 3 ;;
        *) arguments+=("$1") ;;
    esac
    shift
done
if [ $signing = yes ] && is no-runtime; then
    for i in "${!arguments[@]}"; do [ "${arguments[$i]}" != runtime ] || arguments[$i]=kill; done
fi
if [ $signing = yes ] && is extra-rights; then arguments=(--entitlements "$here/rights.plist" "${arguments[@]}"); fi
if [ $signing = yes ] && is tampering; then
    for item in "${arguments[@]}"; do
        [ ! -d "$item" ] || { mkdir "$item/Contents/Resources"; echo x > "$item/Contents/Resources/added"; }
    done
fi
if [ $signing = yes ] && is no-sign; then echo "errSecInternalComponent" >&2; exit 1; fi
/usr/bin/codesign "${arguments[@]}" || exit $?
case "${arguments[*]}" in *--verbose=2*) is no-timestamp || echo "Timestamp=now" >&2 ;; esac
""",
    "xcrun": """
id=01234567-89ab-cdef-0123-456789abcdef
case "$1 $2" in
    "notarytool submit")
        ! is hang || hang_while hang
        ! is no-submit || exit 1
        echo "{\\"id\\": \\"$id\\", \\"status\\": \\"done\\"}" ;;
    "notarytool log")
        if is not-ready; then rm "$state/not-ready"; exit 1; fi
        ! is hang-log || hang_while hang-log
        if is no-log-file; then rm "$state/no-log-file"; exit 0; fi
        ! is published-meanwhile || echo "false 77" > "$state/releases"
        [ "$3" = "$id" ] || exit 1
        if is invalid; then echo '{"status": "Invalid", "issues": [{"message": "bad"}]}' > "$4"
        elif is remarks; then echo '{"status": "Accepted", "issues": [{"message": "careful"}]}' > "$4"
        else echo '{"status": "Accepted", "issues": null}' > "$4"; fi ;;
    "stapler staple") ! is no-ticket || exit 0; ! is no-staple && echo ticket > "$3/Contents/CodeResources" ;;
    "stapler validate") for app; do :; done; [ -f "$app/Contents/CodeResources" ] ;;
    *) exit 9 ;;
esac
""",
    "spctl": """
for app; do :; done
if is refused; then echo "$app: rejected" >&2; exit 3; fi
echo "$app: accepted" >&2
if is not-notarized; then echo "source=Developer ID" >&2; else echo "source=Notarized Developer ID" >&2; fi
""",
    "gh": """
case "$1 $2" in
    "api --paginate") cat "$state/releases" ;;
    api*) cat "$state/assets" ;;
    "release download") while [ $# -gt 1 ]; do [ "$1" = --dir ] && cp "$here"/draft/*.zip "$2"; shift; done ;;
    "attestation verify") ! is other-build ;;
    "release upload") cp "$4" "$here/uploaded.zip" ;;
    *) exit 9 ;;
esac
""",
}

SHARED_CACHE = None


def setUpModule():
    global SHARED_CACHE
    folder = tempfile.TemporaryDirectory()
    unittest.addModuleCleanup(folder.cleanup)
    SHARED_CACHE = Path(folder.name).resolve()


def run(*command, **options):
    return subprocess.run(command, check=True, capture_output=True, text=True, **options).stdout.strip()


@unittest.skipUnless(sys.platform == "darwin", "signing runs on macOS only")
class SigningTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.home = self.folder / "home"
        self.tools = self.folder / "tools"
        self.state = self.tools / "state"
        for path in (self.home / ".config/release-signing", self.state, self.tools / "draft"):
            path.mkdir(parents=True)
        for name, body in STAND_INS.items():
            (self.tools / name).write_text(PREFIX + body)
            (self.tools / name).chmod(0o755)
        self.keychain = self.folder / "test.keychain-db"
        self.keychain.write_text("not a keychain")
        self.settings = self.home / ".config/release-signing/config"
        # Apple'ın araç kısayolları önbelleğini burada tutar; ortak klasör testleri hızlandırır
        # Apple's tool shims keep their cache here; one shared folder makes the tests fast
        self.temporary = SHARED_CACHE / "tmp"
        self.temporary.mkdir(exist_ok=True)
        self.search_list = f'    "{self.home}/login.keychain-db"\n    "/Library/Other Keychains/x.keychain"\n'
        self.record = self.settings.with_name("signed-commits")
        self.make_repository()
        self.make_draft()
        self.reset()

    def reset(self, *states):
        """Önceki koşudan hiçbir iz kalmaz; yalnızca verilen durumlar açıktır.
        Nothing is left of an earlier run; only the given states are on."""
        shutil.rmtree(self.state)
        self.state.mkdir()
        for state in states:
            (self.state / state).touch()
        (self.state / "search-list").write_text(self.search_list)
        (self.state / "releases").write_text("true 77\n")
        (self.state / "assets").write_text(UNSIGNED + "\n")
        for path in (self.tools / "calls", self.tools / "uploaded.zip", self.record, self.clone / "extra"):
            path.unlink(missing_ok=True)
        for path in self.temporary.glob("tmp.*"):
            shutil.rmtree(path)
        self.settings.write_text(
            f"# test\nIDENTITY_SHA1={SHA1}\nTEAM={TEAM}\nKEYCHAIN={self.keychain}\nNOTARY_PROFILE=test\n"
        )
        self.settings.chmod(0o644)

    @contextmanager
    def case(self, name, *states):
        """Öncekilerden bağımsız bir durum / A case that does not depend on the ones before it"""
        with self.subTest(name):
            self.reset(*states)
            yield

    def git(self, *arguments):
        return run("git", "-C", str(self.clone), *arguments, env={**os.environ, "HOME": str(self.home)})

    def make_repository(self):
        """Betiğin sahte araçları bulması için yalnızca araç yolu satırı değiştirilir.
        Only the line with the tool path is changed, so that the script finds the stand-ins."""
        remote = self.folder / "github" / f"{REPOSITORY}"
        (self.home / ".gitconfig").write_text(
            f'[url "{self.folder}/github/"]\n\tinsteadOf = https://github.com/\n'
            f'[user]\n\tname = test\n\temail = {"test" + "@users.noreply.github.com"}\n'
        )
        run("git", "init", "--quiet", "--bare", "--initial-branch=main", str(remote))
        self.clone = self.folder / "clone"
        run("git", "init", "--quiet", "--initial-branch=main", str(self.clone))
        (self.clone / "scripts").mkdir()
        (self.clone / "Config").mkdir()
        (self.clone / "Config/App.xcconfig").write_text(SETTINGS)
        for name in ("release_info.py", "code_order.py", "sign-release.sh", "verify-release.sh", "check-signed-zip.sh"):
            shutil.copy(ROOT / "scripts" / name, self.clone / "scripts" / name)
        script = self.clone / "scripts/sign-release.sh"
        text = script.read_text(encoding="utf-8")
        self.assertEqual(text.count('\nTOOL_PATH="'), 1)
        script.write_text(text.replace('\nTOOL_PATH="', f'\nTOOL_PATH="{self.tools}:'), encoding="utf-8")
        self.git("add", "--all")
        self.git("commit", "--quiet", "--message", "first")
        self.git("tag", TAG)
        self.git("push", "--quiet", str(remote), "main", TAG)

    def make_draft(self, entitlements=None):
        app = self.folder / "Sample.app"
        shutil.rmtree(app, ignore_errors=True)
        (app / "Contents/MacOS").mkdir(parents=True)
        information = {
            "CFBundleExecutable": "Sample", "CFBundleIdentifier": "org.example.sample",
            "CFBundleShortVersionString": "1.2.3", "CFBundlePackageType": "APPL",
        }
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(information))
        for name in ("Sample", "helper"):
            shutil.copy("/usr/bin/true", app / "Contents/MacOS" / name)
        options = []
        if entitlements:
            (self.folder / "e.plist").write_bytes(plistlib.dumps(entitlements))
            options = ["--entitlements", str(self.folder / "e.plist")]
        for item in (app / "Contents/MacOS/helper", app):
            run("codesign", "--force", "--sign", "-", "--options", "runtime", *options, str(item))
        archive = self.tools / "draft" / UNSIGNED
        run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", str(app), str(archive))

    def sign(self, answers=(TAG,), tag=TAG, when_waiting=None):
        """Betiği gerçek bir uçbirimde çalıştırır / Runs the script on a real terminal"""
        environment = {
            "HOME": str(self.home), "TMPDIR": str(self.temporary), "TERM": "dumb",
            "PATH": "/nowhere", "GH_REPO": "other/repository",
        }
        process, terminal = pty.fork()
        if process == 0:
            # Arka planda koşan testten kalan "yok say" ayarı betiğe geçmesin
            # A test run in the background must not pass its ignored signals on to the script
            for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
                signal.signal(number, signal.SIG_DFL)
            os.chdir(self.clone)
            os.execve("/bin/bash", ["/bin/bash", "-p", "scripts/sign-release.sh", tag], environment)
        answers, output, answered = list(answers), "", 0
        deadline = time.monotonic() + LIMIT
        closed = False
        while time.monotonic() < deadline:
            if when_waiting and self.waiting_tool():
                closed = when_waiting(process, terminal) == "closed"
                when_waiting = None
                if closed:
                    break
            if not select.select([terminal], [], [], 0.05)[0]:
                continue
            try:
                data = os.read(terminal, 65536)
            except OSError:
                break
            if not data:
                break
            output += data.decode("utf-8", "replace")
            while output.count("\r\n> ") > answered:
                answered += 1
                answer = answers.pop(0) if answers else ""
                # Gizli okunan soruda, `read -s` yankıyı kapatınca yazılır
                # At a prompt that is read in silence, type once `read -s` has turned the echo off
                if answer and "type nothing here" in output.split("\r\n> ")[answered - 1]:
                    while termios.tcgetattr(terminal)[3] & termios.ECHO and time.monotonic() < deadline:
                        time.sleep(0.01)
                os.write(terminal, answer.encode() + b"\n")
        if not closed:
            os.close(terminal)
        while time.monotonic() < deadline:
            finished, status = os.waitpid(process, os.WNOHANG)
            if finished:
                self.output = output
                return os.waitstatus_to_exitcode(status)
            time.sleep(0.02)
        # Alt süreçler de durur ki sonraki duruma yazmasınlar / Its children stop too, so they cannot write into the next case
        with suppress(ProcessLookupError, PermissionError):
            os.killpg(process, signal.SIGKILL)
        os.waitpid(process, 0)
        self.fail(f"the script did not end:\n{output}")

    def waiting_tool(self):
        """Takılan aracın süreç numarası ya da boş metin / The process id of the hanging tool, or an empty text"""
        path = self.state / "waiting"
        return path.read_text().strip() if path.exists() else ""

    def calls(self, tool=""):
        path = self.tools / "calls"
        lines = path.read_text().splitlines() if path.exists() else []
        return [line for line in lines if line.startswith(tool)]

    def assert_locked(self):
        used = [line for line in self.calls("security") if "list-keychains" not in line]
        self.assertEqual((self.state / "search-list").read_text(), self.search_list)
        self.assertIn(f"security unlock-keychain {self.keychain}", used)
        self.assertEqual(used[-1], f"security lock-keychain {self.keychain}")

    def assert_hanging_tool_stopped(self):
        """Betik bittikten sonra takılan araç çalışmaya devam etmez
        The hanging tool does not keep running after the script has ended"""
        process = int(self.waiting_tool())
        deadline = time.monotonic() + LIMIT
        while time.monotonic() < deadline:
            try:
                os.kill(process, 0)
            except (ProcessLookupError, PermissionError):
                return
            time.sleep(0.02)
        self.fail(f"the hanging tool is still running as process {process}")

    def assert_never_opened(self):
        self.assertFalse([line for line in self.calls("security") if "unlock" in line])

    def assert_nothing_uploaded(self):
        self.assertFalse((self.tools / "uploaded.zip").exists())
        self.assertFalse(self.record.exists())
        # Geçici kopyalar kalmaz / No temporary copies are left behind
        self.assertEqual(list(self.temporary.glob("tmp.*")), [])

    def test_whole_way(self):
        self.assertEqual(self.sign(), 0, getattr(self, "output", ""))
        self.assert_locked()
        calls = self.calls()
        signing = [line for line in calls if f"--sign {SHA1}" in line]
        self.assertEqual([line.rsplit("/", 1)[1] for line in signing], ["helper", "Sample.app"])
        for line in signing:
            self.assertIn(f"--keychain {self.keychain} --options runtime --timestamp ", line)
        attestation = self.calls("gh attestation")[0]
        self.assertIn(
            f"--cert-identity https://github.com/{REPOSITORY}/.github/workflows/release.yml@refs/tags/{TAG}",
            attestation,
        )
        self.assertIn(f"--source-digest {self.git('rev-parse', 'HEAD')}", attestation)
        self.assertIn(f"--repo {REPOSITORY} ", attestation)
        self.assertIn(f"--source-ref refs/tags/{TAG} ", attestation)
        self.assertIn("--deny-self-hosted-runners", attestation)
        # Kodun her parçasında beklenen ekip istenir / The expected team is required of every piece of code
        required = [line for line in calls if "--test-requirement==anchor apple generic" in line]
        self.assertEqual(len(required), 2)
        for line in required:
            self.assertIn(f'certificate leaf[subject.OU] = "{TEAM}"', line)
        # Zincir, Apple beklenirken kapalıdır; günlük okunur okunmaz ve yüklemeden önce yine kapanır
        # The keychain is closed while Apple works, and again right after the log is read, before the upload
        submitted = next(i for i, line in enumerate(calls) if "notarytool submit" in line)
        self.assertEqual(calls[submitted + 1], f"security lock-keychain {self.keychain}")
        last_lock = max(i for i, line in enumerate(calls) if line.startswith("security lock-keychain"))
        self.assertLess(next(i for i, line in enumerate(calls) if "notarytool log" in line), last_lock)
        self.assertLess(last_lock, next(i for i, line in enumerate(calls) if "stapler staple" in line))
        # Parola hiçbir çağrıda geçmez; hiçbir çağrı yayınlamaz / No call carries a password; none publishes
        self.assertFalse([line for line in calls if " -p " in line or "--password" in line])
        self.assertFalse([line for line in calls if "release edit" in line or "release create" in line])
        self.assertIn("Nothing was published", self.output)
        self.assertIn(self.git("rev-parse", "HEAD"), self.record.read_text())
        run(
            "bash", str(ROOT / "scripts/verify-release.sh"),
            str(self.tools / "uploaded.zip"), str(self.tools / "draft" / UNSIGNED),
        )
        # Değiştirilen bir bayt fark olarak bildirilir / A changed byte is reported as a difference
        changed = self.folder / "changed"
        run("ditto", "-x", "-k", str(self.tools / "uploaded.zip"), str(changed))
        information = changed / "Sample.app/Contents/Info.plist"
        information.write_bytes(information.read_bytes().replace(b"APPL", b"APPM"))
        archive = self.folder / "changed.zip"
        run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", str(changed / "Sample.app"), str(archive))
        result = subprocess.run(
            ["bash", str(ROOT / "scripts/verify-release.sh"), str(archive), str(self.tools / "draft" / UNSIGNED)],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("NOT the same", result.stderr)

    def test_review_starts_at_the_last_signed_commit(self):
        first = self.git("rev-parse", "HEAD")
        self.record.write_text(f"v1.2.2 {first}\nv9.9.9 {'f' * 40}\n")
        self.git("commit", "--quiet", "--allow-empty", "--message", "second")
        self.git("tag", "--force", TAG)
        self.git("push", "--quiet", "--force", str(self.folder / "github" / REPOSITORY), "main", TAG)
        self.assertEqual(self.sign(answers=("no",)), 1)
        self.assertIn(f"v1.2.2, commit {first}", self.output)
        self.assertIn(f"diff --no-ext-diff --no-textconv {first} HEAD", self.output)
        self.assertIn("Commits since then: 1", self.output)

    def test_review_covers_everything_the_first_time(self):
        self.assertEqual(self.sign(answers=("yes",)), 1)
        self.assertIn("the whole source is new", self.output)
        self.assert_never_opened()
        self.assert_nothing_uploaded()

    def test_files_a_diff_hides_are_named(self):
        (self.clone / ".gitattributes").write_text("hidden.txt -diff\n")
        (self.clone / "hidden.txt").write_text("x\n")
        self.git("add", "--all")
        self.git("commit", "--quiet", "--message", "hide")
        self.git("tag", "--force", TAG)
        self.git("push", "--quiet", "--force", str(self.folder / "github" / REPOSITORY), "main", TAG)
        self.assertEqual(self.sign(answers=("no",)), 1)
        self.assertRegex(self.output, r"does not show; open them one by one:\s+hidden.txt")

    def test_apple_can_be_asked_again(self):
        self.reset("not-ready", "no-log-file")
        # Bekleme sorusuna yazılan metin ekrana çıkmaz / Text typed at the waiting prompt is not shown
        self.assertEqual(self.sign(answers=(TAG, "typed by mistake")), 0)
        self.assertNotIn("typed by mistake", self.output)
        self.assert_locked()
        self.assertEqual(len(self.calls("security unlock-keychain")), 4)

    def test_stops_before_the_keychain_opens(self):
        def not_draft():
            (self.state / "releases").write_text("false 77\n")

        def two_releases():
            (self.state / "releases").write_text("true 77\ntrue 78\n")

        def signed_already():
            (self.state / "releases").write_text("true 77\n")
            (self.state / "assets").write_text(f"{UNSIGNED}\n{SIGNED}\n")

        def changed_copy():
            (self.clone / "extra").write_text("x")

        def other_commit():
            self.git("commit", "--quiet", "--allow-empty", "--message", "local")

        def not_on_main():
            self.git("commit", "--quiet", "--allow-empty", "--message", "not merged")
            self.git("tag", "--force", TAG)
            self.git("push", "--quiet", "--force", str(self.folder / "github" / REPOSITORY), TAG)

        cases = (
            (not_draft, "must be a draft"), (two_releases, "exactly one release"),
            (signed_already, "delete it there first"), (changed_copy, "fresh clone"),
            (other_commit, "not at the commit of tag"), (not_on_main, "not on the main branch"),
        )
        for prepare, message in cases:
            with self.case(prepare.__name__):
                prepare()
                self.assertEqual(self.sign(), 1)
                self.assertIn(message, self.output)
                self.assert_never_opened()
                self.assert_nothing_uploaded()

    def test_other_build_is_refused(self):
        self.reset("other-build")
        self.assertEqual(self.sign(), 1)
        self.assertIn("attestation does not match", self.output)
        self.assert_never_opened()

    def test_unknown_entitlements_are_refused(self):
        self.make_draft(entitlements={"com.apple.security.get-task-allow": True})
        self.assertEqual(self.sign(), 1)
        self.assertIn("entitlements this script does not know", self.output)
        self.assert_never_opened()

    def test_settings(self):
        good = self.settings.read_text()
        cases = (
            (good + "PASS" + "WORD=x\n", "must hold no password"),
            (good.replace(SHA1, "My Name"), "IDENTITY_SHA1"),
            (good.replace("test.keychain-db", "missing.keychain-db"), "KEYCHAIN"),
        )
        for text, message in cases:
            with self.case(message):
                self.settings.write_text(text)
                self.assertEqual(self.sign(), 1)
                self.assertIn(message, self.output)
                self.assert_never_opened()
        self.reset()
        self.settings.chmod(0o666)
        self.assertEqual(self.sign(), 1)
        self.assertIn("others can write", self.output)
        self.assert_never_opened()
        self.reset()
        self.assertEqual(self.sign(tag="v1.2.3;id"), 1)
        self.assertIn("the tag must look like", self.output)
        self.assert_never_opened()

    def test_shipped_archive_is_checked(self):
        """İmza atılmış ama eksikse dosya yüklenmez / A signature that lacks something is not uploaded"""
        (self.tools / "rights.plist").write_bytes(plistlib.dumps({"com.apple.security.cs.debugger": True}))
        for state, message in (
            ("no-runtime", "no hardened runtime"), ("no-timestamp", "no secure timestamp"),
            ("extra-rights", "unexpected entitlements"), ("tampering", "NOT the same"), ("no-ticket", "no valid notarization ticket"),
            ("published-meanwhile", "it must be a draft"),
        ):
            with self.case(state, state):
                self.assertEqual(self.sign(), 1)
                self.assertIn(message, self.output)
                self.assert_locked()
                self.assert_nothing_uploaded()

    def test_locks_after_every_failure(self):
        for state, message in (
            ("no-unlock", ""), ("no-sign", "errSecInternalComponent"), ("no-submit", "did not take"),
            ("invalid", "not notarized"), ("no-staple", ""), ("other-team", "expected Developer ID"),
            ("refused", "Gatekeeper refuses"), ("not-notarized", "does not see a notarized app"),
        ):
            with self.case(state, state):
                self.assertNotEqual(self.sign(), 0)
                self.assertIn(message, self.output)
                self.assert_locked()
                self.assert_nothing_uploaded()

    def test_remarks_of_apple_need_an_answer(self):
        self.reset("remarks")
        self.assertEqual(self.sign(answers=(TAG, "", "")), 1)
        self.assert_locked()
        self.assert_nothing_uploaded()
        self.reset("remarks")
        self.assertEqual(self.sign(answers=(TAG, "", "continue")), 0)

    def test_locks_when_interrupted(self):
        def control_c(process, terminal):
            os.write(terminal, b"\x03")

        def terminate(process, terminal):
            os.kill(process, signal.SIGTERM)

        def close_window(process, terminal):
            os.close(terminal)
            return "closed"

        for state, action, code in (
            ("hang", control_c, 130), ("hang", terminate, 143), ("hang", close_window, 129),
            # Zincir bir kez kilitlendikten sonra da / Also after the keychain was locked once
            ("hang-log", control_c, 130), ("not-ready hang-log", control_c, 130),
            # Parola sorusu sırasında; pencere kapanınca önce soru hata verir
            # While the password is being asked; when the window closes the prompt fails first
            ("hang-unlock", control_c, 130), ("hang-unlock", close_window, 1),
        ):
            with self.case(f"{state}, {action.__name__}", *state.split()):
                self.assertEqual(self.sign(when_waiting=action), code)
                self.assert_hanging_tool_stopped()
                self.assert_locked()
                self.assert_nothing_uploaded()

    def test_unreadable_search_list_is_left_alone(self):
        for text in ("", "something else\n", '    "/first.keychain-db"\nsomething else\n'):
            with self.case(text):
                (self.state / "search-list").write_text(text)
                self.assertEqual(self.sign(), 1)
                self.assertIn("search list", self.output)
                self.assertEqual((self.state / "search-list").read_text(), text)
                self.assert_never_opened()

    def test_keychain_that_is_always_on_the_list_stays_there(self):
        self.search_list += f'    "{self.keychain}"\n'
        (self.state / "search-list").write_text(self.search_list)
        self.assertEqual(self.sign(), 0)
        self.assert_locked()

    def test_says_so_when_the_keychain_stays_open(self):
        self.reset("no-lock")
        self.assertEqual(self.sign(), 1)
        self.assertIn("could NOT be locked", self.output)
        self.assert_nothing_uploaded()


if __name__ == "__main__":
    unittest.main()
