"""İmzalama betiğinin testleri. `security`, `codesign`, `xcrun`, `spctl` ve `gh` sahtedir; gerçek
kimlik, anahtar zinciri ve ağ kullanılmaz. Sahte `codesign` kimlik yerine ad hoc imza atar.
Tests of the signing script. `security`, `codesign`, `xcrun`, `spctl` and `gh` are stand-ins; no real
identity, keychain or network is used. The stand-in `codesign` signs ad hoc in place of the identity.
"""

import hashlib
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

import check_bundle
import code_order

# macOS dışında da yüklenebilmelidir; `libc` yalnızca macOS testlerinde çağrılır
# Must load outside macOS as well; `libc` is only called by the macOS tests
if sys.platform == "darwin":
    import check_attributes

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
FACTS = {"name": "Sample", "bundle_id": "org.example.sample"}
LIST = "Contents/Library/LaunchDaemons/org.example.sample.helper.plist"
# Gerçek bir Developer ID imzası ad hoc imzadan çok büyüktür: yalnızca CMS için yaklaşık 18 KB ayrılır. Aşağıdaki
# iç koşul imzaya sıfır olmayan baytlar koyar (artık bunlardan kalır), `--signature-size` de CMS yerini ayırır.
# İkisiyle imza her mimaride 16 KB'den, yani bir sayfadan fazla büyür. Her kod bu koşulu sağlar; `codesign` daha
# büyük bir koşulu kabul etmez.
# A real Developer ID signature is much larger than an ad hoc one: about 18 KB are reserved for the CMS alone. The
# internal requirement below puts bytes that are not zero into the signature (the remains come from these), and
# `--signature-size` reserves the CMS space. Together a signature grows by more than 16 KB, more than a page, in
# every architecture. Any code satisfies the requirement; `codesign` does not take a much larger one.
LARGE_REQUIREMENT = "designated => " + " or ".join(
    ['!identifier "none"'] + [f'identifier "{"v" * 63}{number}"' for number in range(60)]
)
CMS_SIZE = "18000"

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
    times=$(grep -c unlock-keychain "$here/calls")
    # İkinci açılışta takılır; `swallow` ile Ctrl+C'yi yakalayıp yalnızca hata döner
    # Hangs at the second opening; with `swallow` it catches the Ctrl+C and only returns an error
    if [ "$times" -eq 2 ] && is hang-second-unlock; then
        ! is swallow || trap 'exit 1' INT
        echo $$ > "$state/waiting"; read -r _ < /dev/tty; exit 1
    fi
    # Yanlış parola: ikinci açılıştan başlayarak / A wrong password: from the second opening on
    ! { is no-second-unlock && [ "$times" -gt 1 ]; } || exit 1
    ! { is mistyped-once && [ "$times" -eq 2 ]; } || exit 1
    ! { is mistyped-twice && [ "$times" -ge 2 ] && [ "$times" -le 3 ]; } || exit 1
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
        --test-requirement=*)
            # Koşul en azından geçerli bir koşuldur / The requirement at least is a valid one
            /usr/bin/csreq -r "${1#--test-requirement=}" -t > /dev/null || exit 4
            ! is other-team || exit 3 ;;
        *) arguments+=("$1") ;;
    esac
    shift
done
if [ $signing = yes ] && is no-runtime; then
    for i in "${!arguments[@]}"; do [ "${arguments[$i]}" != runtime ] || arguments[$i]=kill; done
fi
if [ $signing = yes ]; then
    arguments=(-r "$here/large-requirement" --signature-size "$(cat "$here/cms-size")" "${arguments[@]}")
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
        (self.tools / "large-requirement").write_text(LARGE_REQUIREMENT)
        (self.tools / "cms-size").write_text(CMS_SIZE)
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
        for name in (
            "release_info.py", "code_order.py", "check_attributes.py", "check_bundle.py",
            "sign-release.sh", "verify-release.sh", "check-signed-zip.sh",
        ):
            shutil.copy(ROOT / "scripts" / name, self.clone / "scripts" / name)
        script = self.clone / "scripts/sign-release.sh"
        text = script.read_text(encoding="utf-8")
        self.assertEqual(text.count('\nTOOL_PATH="'), 1)
        script.write_text(text.replace('\nTOOL_PATH="', f'\nTOOL_PATH="{self.tools}:'), encoding="utf-8")
        self.git("add", "--all")
        self.git("commit", "--quiet", "--message", "first")
        self.git("tag", TAG)
        self.git("push", "--quiet", str(remote), "main", TAG)

    def make_draft(self, entitlements=None, change=None):
        app = self.folder / "Sample.app"
        shutil.rmtree(app, ignore_errors=True)
        for name in check_bundle.expected_files(FACTS):
            (app / name).parent.mkdir(parents=True, exist_ok=True)
            (app / name).write_text("text\n")
        shutil.rmtree(app / "Contents/_CodeSignature")
        (app / LIST).write_bytes(plistlib.dumps(check_bundle.expected_list(FACTS)))
        information = {
            "CFBundleExecutable": "Sample", "CFBundleIdentifier": "org.example.sample",
            "CFBundleShortVersionString": "1.2.3", "CFBundlePackageType": "APPL",
        }
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(information))
        for name in ("Sample", "SampleHelper"):
            (app / "Contents/MacOS" / name).unlink()
            shutil.copy("/usr/bin/true", app / "Contents/MacOS" / name)
        if change:
            change(app)
        options = []
        if entitlements:
            (self.folder / "e.plist").write_bytes(plistlib.dumps(entitlements))
            options = ["--entitlements", str(self.folder / "e.plist")]
        for item in code_order.code_in(app):
            self.sign_ad_hoc(item, "--options", "runtime", *options)
        archive = self.tools / "draft" / UNSIGNED
        run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", str(app), str(archive))

    @staticmethod
    def sign_ad_hoc(item, *options):
        # Gerçek yardımcının kimliği içindeki Info.plist'ten gelir / The real helper has its identifier from its Info.plist
        identifier = ["--identifier", "org.example.sample.helper"] if item.name == "SampleHelper" else []
        run("codesign", "--force", "--sign", "-", *identifier, *options, str(item))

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
        self.assertEqual([line.rsplit("/", 1)[1] for line in signing], ["SampleHelper", "Sample.app"])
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
        for line, identifier in zip(required, ("org.example.sample.helper", "org.example.sample")):
            self.assertIn(f'certificate leaf[subject.OU] = "{TEAM}"', line)
            # Her parçanın tam kimliği de / The exact identifier of each piece as well
            self.assertIn(f'and identifier "{identifier}" ', line)
        # İmzalı kopya, Apple'a gönderilmeden önce ve zincir kilitliyken derlemeyle karşılaştırılır
        # The signed copy is compared with the build before it goes to Apple, while the keychain is locked
        submitted = next(i for i, line in enumerate(calls) if "notarytool submit" in line)
        between = calls[calls.index(signing[-1]) + 1 : submitted]
        locked = between.index(f"security lock-keychain {self.keychain}")
        compared = next(i for i, line in enumerate(between) if "--remove-signature" in line)
        reopened = between.index(f"security unlock-keychain {self.keychain}")
        self.assertLess(locked, compared)
        self.assertLess(compared, reopened)
        self.assertEqual(reopened, len(between) - 1)
        # Zincir, Apple beklenirken kapalıdır; günlük okunur okunmaz ve yüklemeden önce yine kapanır
        # The keychain is closed while Apple works, and again right after the log is read, before the upload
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
        self.assertEqual(len(self.calls("security unlock-keychain")), 5)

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

    def test_unexpected_bundles_are_never_signed(self):
        """Fazladan bir program Developer ID imzası almamalı / An extra program must not get a Developer ID signature"""
        def extra_program(app):
            shutil.copy("/usr/bin/true", app / "Contents/MacOS/extra")

        def no_helper(app):
            (app / "Contents/MacOS/SampleHelper").unlink()

        def starts_by_itself(app):
            values = {**check_bundle.expected_list(FACTS), "RunAtLoad": True}
            (app / LIST).write_bytes(plistlib.dumps(values))

        for change, message in (
            (extra_program, "unexpected file: 'Contents/MacOS/extra'"),
            (no_helper, "missing file: Contents/MacOS/SampleHelper"),
            (starts_by_itself, "the launchd list is not the expected one"),
        ):
            with self.case(change.__name__):
                self.make_draft(change=change)
                self.assertEqual(self.sign(), 1)
                self.assertIn(message, self.output)
                self.assert_never_opened()
                self.assert_nothing_uploaded()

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
        # Derlemeden farklı olan imza Apple'a gönderilmez / A signature that differs from the build never reaches Apple
        for state, message in (
            ("no-runtime", "the signature flags differ"), ("extra-rights", "the entitlements differ"),
            ("tampering", "the file list, links or permissions differ"),
        ):
            with self.case(state, state):
                self.assertEqual(self.sign(), 1)
                self.assertIn(message, self.output)
                self.assertFalse(self.calls("xcrun notarytool"))
                self.assert_locked()
                self.assert_nothing_uploaded()
        for state, message in (
            ("no-timestamp", "no secure timestamp"), ("no-ticket", "no valid notarization ticket"),
            ("published-meanwhile", "it must be a draft"),
        ):
            with self.case(state, state):
                self.assertEqual(self.sign(), 1)
                self.assertIn(message, self.output)
                self.assert_locked()
                self.assert_nothing_uploaded()

    def test_signed_zip_check_on_its_own(self):
        """Homebrew işi ve kullanıcılar bu denetimi karşılaştırmadan önce çalıştırır
        The Homebrew job and users run this check without the comparison before it"""
        app = self.folder / "Sample.app"
        for options, message in (
            (["--options", "runtime"], ""),
            ([], "no hardened runtime"),
            (["--options", "runtime", "--entitlements", str(self.tools / "rights.plist")], "unexpected entitlements"),
        ):
            with self.case(message):
                (self.tools / "rights.plist").write_bytes(plistlib.dumps({"com.apple.security.cs.debugger": True}))
                for item in code_order.code_in(app):
                    self.sign_ad_hoc(item, *options)
                (app / "Contents/CodeResources").write_text("ticket\n")
                archive = self.folder / "candidate.zip"
                run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", str(app), str(archive))
                (app / "Contents/CodeResources").unlink()
                result = subprocess.run(
                    ["bash", str(self.clone / "scripts/check-signed-zip.sh"), str(archive), TEAM],
                    capture_output=True, text=True,
                    env={**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}"},
                )
                self.assertEqual(result.returncode, 1 if message else 0, result.stdout + result.stderr)
                self.assertIn(message, result.stderr)

    def test_mistyped_password_before_the_submission_is_asked_again(self):
        """İkinci açılış üç kez denenir; her denemeden önce zincir kilitlenir
        The second opening is tried three times; the keychain is locked before every new try"""
        unlock = f"security unlock-keychain {self.keychain}"
        lock = f"security lock-keychain {self.keychain}"
        for state, tries in (("mistyped-once", 2), ("mistyped-twice", 3)):
            with self.case(state, state):
                self.assertEqual(self.sign(), 0, self.output)
                self.assertIn(f"attempt {tries} of 3", self.output)
                calls = self.calls()
                submitted = next(i for i, line in enumerate(calls) if "notarytool submit" in line)
                used = [line for line in calls[:submitted] if line in (lock, unlock)]
                # İlk kilit ve açılış imza içindir / The first lock and opening are for signing
                self.assertEqual(used, [lock, unlock] + [lock, unlock] * tries)
                self.assert_locked()
        with self.case("no-second-unlock", "no-second-unlock"):
            self.assertEqual(self.sign(), 1)
            self.assertIn("did not open in three attempts", self.output)
            self.assertEqual(len(self.calls("security unlock-keychain")), 4)
            self.assertFalse(self.calls("xcrun notarytool"))
            self.assert_locked()
            self.assert_nothing_uploaded()

    def test_control_c_at_the_second_password_ends_at_once(self):
        def control_c(process, terminal):
            os.write(terminal, b"\x03")

        for states in (("hang-second-unlock",), ("hang-second-unlock", "swallow")):
            with self.case(" ".join(states), *states):
                self.assertEqual(self.sign(when_waiting=control_c), 130, self.output)
                self.assertNotIn("Try again", self.output)
                self.assertEqual(len(self.calls("security unlock-keychain")), 2)
                self.assertFalse(self.calls("xcrun notarytool"))
                self.assert_hanging_tool_stopped()
                self.assert_locked()
                self.assert_nothing_uploaded()

    def test_checks_never_pass_without_reaching_their_end(self):
        """macOS'un bash'i tanımsız bir değişkende, EXIT tuzağı varken, 0 ile çıkabilir
        The bash of macOS can exit with 0 on an unset variable when there is an EXIT trap"""
        self.assertEqual(self.sign(), 0, getattr(self, "output", ""))
        signed, unsigned = str(self.tools / "uploaded.zip"), str(self.tools / "draft" / UNSIGNED)
        for name, last, arguments, code in (
            ("check-signed-zip.sh", 'echo "Signature, team', (signed, TEAM), 1),
            ("verify-release.sh", 'echo "Same app', (signed, unsigned), 2),
        ):
            with self.subTest(name):
                script = self.clone / "scripts" / name
                text = script.read_text(encoding="utf-8")
                self.assertEqual(text.count(f"\n{last}"), 1)
                script.write_text(text.replace(f"\n{last}", f'\n: "$never_set"\n{last}'), encoding="utf-8")
                result = subprocess.run(
                    ["/bin/bash", str(script), *arguments], capture_output=True, text=True,
                    env={**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}"},
                )
                self.assertIn("unbound variable", result.stderr)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)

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


# Uygulamadaki kodlar: her tür bir kez / The code in the app: each kind once
TOOL = "Contents/Library/Tool.bundle"
DATA = "Contents/Resources/Data.bundle"
HELPER = "Contents/MacOS/helper"


@unittest.skipUnless(sys.platform == "darwin", "signing runs on macOS only")
class VerifyReleaseTests(unittest.TestCase):
    """Karşılaştırma betiği tek başına, ad hoc imzalarla. İmzalı kopyanın imzaları bilerek büyüktür.
    The comparison script on its own, with ad hoc signatures. Those of the signed copy are large on purpose."""

    @classmethod
    def setUpClass(cls):
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        cls.shared = Path(folder.name).resolve()
        requirement = cls.shared / "large-requirement"
        requirement.write_text(LARGE_REQUIREMENT)
        cls.large = ("-r", str(requirement), "--signature-size", CMS_SIZE)
        source = cls.shared / "helper.c"
        source.write_text('#include <stdio.h>\nint main(void) { puts("ORIGINAL"); return 0; }\n')
        run("clang", "-arch", "arm64", "-arch", "x86_64", "-o", str(cls.shared / "helper"), str(source))

        app = cls.shared / "built/Sample.app"
        for bundle, executable in (("", "Sample"), (TOOL, "Tool"), (DATA, None)):
            information = {"CFBundleIdentifier": f"org.example.{(executable or 'data').lower()}"}
            if executable:
                information["CFBundleExecutable"] = executable
                (app / bundle / "Contents/MacOS").mkdir(parents=True)
                shutil.copy("/usr/bin/true", app / bundle / "Contents/MacOS" / executable)
            (app / bundle / "Contents/Resources").mkdir(parents=True, exist_ok=True)
            (app / bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(information))
        (app / DATA / "Contents/Resources/data").write_text("data\n")
        (app / "Contents/Resources/text").write_text("text\n")
        shutil.copy(cls.shared / "helper", app / HELPER)
        cls.sign_all(app)
        cls.unsigned = cls.shared / UNSIGNED
        cls.pack(app, cls.unsigned)

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    @staticmethod
    def sign(path, *options):
        # Verilen bir kimlik sonra geldiği için bunun yerine geçer / A given identifier comes later and wins
        identifier = ["--identifier", "org.example.helper"] if path.name == "helper" else []
        run("codesign", "--force", "--sign", "-", *identifier, *options, str(path))

    @classmethod
    def sign_all(cls, app, *options):
        for item in code_order.code_in(app):
            cls.sign(item, "--options", "runtime", *options)

    @staticmethod
    def pack(app, archive):
        run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", str(app), str(archive))

    def sign_one_architecture(self, path, *options):
        """Yalnızca x86_64 dilimi başka imzalanır / Only the x86_64 slice is signed differently"""
        thin = self.folder / path.name
        run("lipo", str(path), "-thin", "x86_64", "-output", str(thin))
        if options:
            self.sign(thin, *options)
        else:
            run("codesign", "--remove-signature", str(thin))
        run("lipo", str(path), "-replace", "x86_64", str(thin), "-output", str(path))

    def signed(self, before=None, after=None):
        """`before` değişiklikleri imzalanır, `after` imzalanmış kopyayı bozar
        Changes of `before` are signed, `after` spoils the signed copy"""
        app = self.folder / "signed/Sample.app"
        shutil.rmtree(app, ignore_errors=True)
        shutil.copytree(self.shared / "built/Sample.app", app)
        if before:
            before(app)
        self.sign_all(app, *self.large)
        if after:
            after(app)
        (app / "Contents/CodeResources").write_text("ticket\n")
        archive = self.folder / SIGNED
        self.pack(app, archive)
        return archive

    def verify(self, archive, unsigned=None, **environment):
        return subprocess.run(
            ["bash", str(ROOT / "scripts/verify-release.sh"), str(archive), str(unsigned or self.unsigned)],
            capture_output=True, text=True, env={**os.environ, **environment},
        )

    def assert_result(self, result, code, message):
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        self.assertIn(message, result.stderr)
        self.assertNotIn("Same app", result.stdout)

    def assert_same(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Same app", result.stdout)

    def assert_refused(self, cases):
        for name, message, changes in cases:
            with self.subTest(name):
                self.assert_result(self.verify(self.signed(**changes)), 1, f"NOT the same: {message}")

    @staticmethod
    def architecture_sizes(path):
        """Her mimarinin, imzasıyla birlikte boyu / The size of every architecture, its signature included"""
        words = [line.split() for line in run("lipo", "-detailed_info", str(path)).splitlines()]
        return [int(line[1]) for line in words if line[:1] == ["size"]]

    def test_large_signature_leaves_no_trace(self):
        archive = self.signed()
        # İmza her mimaride bir sayfadan fazla büyür / The signature grows by more than a page in every architecture
        for item in ("Contents/MacOS/Sample", HELPER, f"{TOOL}/Contents/MacOS/Tool"):
            small = self.architecture_sizes(self.shared / "built/Sample.app" / item)
            large = self.architecture_sizes(self.folder / "signed/Sample.app" / item)
            self.assertGreater(len(small), 1)
            self.assertEqual(len(small), len(large))
            for before, after in zip(small, large):
                self.assertGreater(after - before, 16 * 1024, item)
        self.assert_same(self.verify(archive))

    def test_attributes_and_access_lists_are_refused(self):
        """Arşive `ditto`'nun bunları koruyan hâliyle girerler / They get into an archive that `ditto` packs with them"""

        def packed(change, name):
            self.signed()
            app = self.folder / "signed/Sample.app"
            archive = self.folder / name
            try:
                change(app)
                # Klasörün içi paketlenir; `--keepParent` uygulama klasörünün özniteliğini koymazdı
                # The folder around the app is packed; `--keepParent` would leave out the attribute of the app folder
                run("ditto", "-c", "-k", str(app.parent), str(archive))
            finally:
                # Erişim listesi klasörün silinmesini engellemesin / The list must not block the removal of the folder
                run("chmod", "-R", "-N", str(app))
            return archive

        def attribute(item):
            return lambda app: run("xattr", "-w", "org.example.extra", "x", str(app / item))

        def access_list(app):
            run("chmod", "+a", "everyone deny delete", str(app / "Contents/Resources"))

        for name, change, message in (
            ("on a file", attribute("Contents/Resources/text"), "extended attributes"),
            ("on a folder", attribute("Contents/Resources"), "extended attributes"),
            ("on the app", attribute(""), "extended attributes"),
            # Satır satır okunan bir liste bunu macOS'unkilerden ayıramazdı
            # A list read line by line could not tell this one from those of macOS
            ("a name with a line break", lambda app: run(
                "xattr", "-w", "com.apple.provenance\ncom.apple.quarantine", "x", str(app / "Contents/Resources/text")
            ), "extended attributes"),
            ("access control list", access_list, "access control lists"),
        ):
            with self.subTest(name):
                archive = packed(change, "with.zip")
                self.assert_result(self.verify(archive), 1, f"NOT the same: {message}")
                result = self.verify(self.signed(), unsigned=archive)
                self.assert_result(result, 1, f"NOT the same: {message}")

    def after_unpacking(self, item, entry):
        """`ditto` açtıktan sonra imzalı kopyadaki bir öğeye erişim listesi koyar. `ditto` kendini gizleyen bir
        listeyi paketleyemez; elle yapılmış bir arşiv yine de taşıyabilir.
        Puts an access control list on an item of the signed copy after `ditto` has unpacked it. `ditto` cannot
        pack a list that hides itself; an archive made by hand could still carry one."""
        return self.tool(
            "ditto",
            '/usr/bin/ditto "$@" || exit\n'
            f'case "$4" in */signed) chmod +a "{entry}" "$4/Sample.app/{item}" ;; esac',
        )

    def test_hidden_access_lists_are_refused(self):
        """`find -acl` bunları görmez / `find -acl` does not see these"""
        archive = self.signed()
        # Yeniden imzalanan ve silinen dosyalar listeyle birlikte giderdi
        # A file that is signed again or removed would take its list with it
        for item in (HELPER, "Contents/CodeResources", "Contents/Resources/text"):
            with self.subTest(item):
                path = self.after_unpacking(item, "everyone deny readsecurity")
                self.assert_result(self.verify(archive, PATH=path), 2, "cannot be examined")

    def test_access_lists_leave_nothing_behind(self):
        own = self.folder / "own"
        own.mkdir()
        # macOS'un `mktemp -d`'si TMPDIR'e bakmaz / `mktemp -d` of macOS does not look at TMPDIR
        path = self.tool("mktemp", f'exec /usr/bin/mktemp -d "{own}/tmp.XXXXXXXX"')

        def check(archive, code, message):
            try:
                self.assert_result(self.verify(archive, PATH=path), code, message)
                self.assertEqual(list(own.iterdir()), [])
            finally:
                # Kalan bir liste testin kendi temizliğini de engellerdi / A list left over would stop the test's own
                run("chmod", "-R", "-N", str(own))

        archive = self.signed()
        app = self.folder / "signed/Sample.app"
        locked = self.folder / "locked.zip"
        try:
            for item in ("Contents/Resources/text", "Contents/Resources", "Contents"):
                run("chmod", "+a", "everyone deny delete", str(app / item))
            run("ditto", "-c", "-k", "--keepParent", str(app), str(locked))
        finally:
            run("chmod", "-R", "-N", str(app))
        with self.subTest("from an archive"):
            check(locked, 1, "NOT the same: access control lists")
        for item in ("Contents/Resources/text", "Contents/Resources"):
            with self.subTest("hidden", item=item):
                self.after_unpacking(item, "everyone deny delete,readsecurity")
                check(archive, 2, "Could not compare")

    def test_downloaded_archive_is_accepted(self):
        """macOS karantina özniteliğini arşivden içindekilere taşır / macOS carries the quarantine on to the contents"""
        archive = self.signed()
        run("xattr", "-w", "com.apple.quarantine", "0083;00000000;Safari;", str(archive))
        unpacked = self.folder / "unpacked"
        run("ditto", "-x", "-k", str(archive), str(unpacked))
        self.assertIn("com.apple.quarantine", run("xattr", str(unpacked / "Sample.app/Contents/Info.plist")))
        self.assert_same(self.verify(archive))

    def test_attributes_of_links_are_listed(self):
        """`ditto` bağın özniteliğini arşive koymaz; denetim yine de bağa bakar, hedefine değil
        `ditto` does not put the attribute of a link into an archive; the check still looks at the link, not its target"""
        root = self.folder / "root"
        root.mkdir()
        (self.folder / "outside").write_text("x")
        (root / "link").symlink_to(self.folder / "outside")
        run("xattr", "-w", "org.example.target", "x", str(self.folder / "outside"))
        self.assertEqual(check_attributes.attributes_in(root), [])
        run("xattr", "-s", "-w", "org.example.link", "x", str(root / "link"))
        self.assertEqual(
            check_attributes.attributes_in(root), [(str(root / "link"), b"org.example.link")]
        )

    def test_entitlements_that_differ_only_as_der_are_refused(self):
        """İmzadaki DER'de `true` başka bir baytla yazılır; XML görünümü aynı kalır
        `true` is written with another byte in the DER of the signature; the XML view stays the same"""
        rights = self.folder / "rights.plist"
        rights.write_bytes(plistlib.dumps({"com.apple.security.cs.debugger": True}))

        def entitled(app):
            # Ad hoc imzada CMS yoktur; bloğun özeti güncellenince imza geçerli kalır
            # An ad hoc signature has no CMS; with the hash of the blob updated the signature stays valid
            self.sign(app / HELPER, "--options", "runtime", "--entitlements", str(rights))
            self.sign(app, "--options", "runtime")

        def other_encoding(app):
            path = app / HELPER
            content = path.read_bytes()
            changed, start = 0, 0
            while (start := content.find(bytes.fromhex("fade7172"), start)) >= 0:
                blob = content[start : start + int.from_bytes(content[start + 4 : start + 8], "big")]
                if len(blob) < 1000 and blob.endswith(b"\x01\x01\xff"):
                    new = blob[:-1] + b"\x01"
                    content = content.replace(hashlib.sha256(blob).digest(), hashlib.sha256(new).digest())
                    content = content[:start] + new + content[start + len(blob) :]
                    changed += 1
                start += 4
            self.assertEqual(changed, 2)
            path.write_bytes(content)
            self.sign(app, "--options", "runtime")

        app = self.folder / "entitled/Sample.app"
        shutil.copytree(self.shared / "built/Sample.app", app)
        entitled(app)
        unsigned = self.folder / "entitled.zip"
        self.pack(app, unsigned)
        signed = self.folder / "signed.zip"
        shutil.copy(unsigned, signed)
        self.assert_same(self.verify(signed, unsigned=unsigned))

        other_encoding(app)
        self.pack(app, signed)
        self.assert_result(
            self.verify(signed, unsigned=unsigned), 1, "NOT the same: the entitlements differ"
        )

    def test_identifiers_that_could_be_cut_are_refused(self):
        def identifier(value):
            def change(app):
                self.sign(app / HELPER, "--options", "runtime", "--identifier", value)
                self.sign(app, "--options", "runtime", *self.large)

            return change

        # İlk satırı, derlemedeki kimliğin aynısıdır / The first line is the identifier of the build
        for value in (
            "org.example.helper\nmore", "org.example.helper\n",
            "org.example.helper\nFormat=Mach-O thin (arm64)", "org.example helper",
        ):
            with self.subTest(value=value):
                result = self.verify(self.signed(after=identifier(value)))
                self.assert_result(result, 2, "characters that are not accepted")

    @staticmethod
    def change_byte(path):
        content = path.read_bytes()
        assert b"ORIGINAL" in content
        path.write_bytes(content.replace(b"ORIGINAL", b"ORIGINAM", 1))

    def test_changed_contents_are_refused(self):
        def resource(app):
            (app / "Contents/Resources/text").write_text("other\n")

        def nested_resource(app):
            (app / DATA / "Contents/Resources/data").write_text("other\n")

        def added(app):
            (app / "Contents/Resources/added").write_text("x\n")

        differ = "the contents differ"
        self.assert_refused((
            ("code byte", differ, {"before": lambda app: self.change_byte(app / HELPER)}),
            ("resource", differ, {"before": resource}),
            ("resource of a nested bundle", differ, {"before": nested_resource}),
            ("added file", "the file list, links or permissions differ", {"before": added}),
        ))

    def test_changed_signature_facts_are_refused(self):
        rights = self.folder / "rights.plist"
        rights.write_bytes(plistlib.dumps({"com.apple.security.cs.debugger": True}))

        def resigned(item, *options):
            # İçteki değişince dıştakiler yeniden imzalanır / The outer code is signed again after an inner change
            def change(app):
                self.sign(app / item, *options)
                self.sign(app, "--options", "runtime", *self.large)

            return {"after": change}

        def one_architecture(*options):
            def change(app):
                self.sign_one_architecture(app / HELPER, *options)
                self.sign(app, "--options", "runtime", *self.large)

            return {"after": change}

        runtime = ("--options", "runtime")
        identifiers, flags, entitlements = (
            "the identifiers differ", "the signature flags differ", "the entitlements differ"
        )
        self.assert_refused((
            ("identifier", identifiers, resigned(TOOL, *runtime, "--identifier", "org.example.other")),
            ("identifier of one architecture", identifiers,
             one_architecture(*runtime, "--identifier", "org.example.other")),
            ("entitlements", entitlements, resigned(TOOL, *runtime, "--entitlements", str(rights))),
            ("entitlements of one architecture", entitlements,
             one_architecture(*runtime, "--entitlements", str(rights))),
            ("no hardened runtime", flags, resigned(HELPER, "--options", "kill")),
            ("one more flag", flags, resigned(TOOL, "--options", "runtime,library")),
        ))

    def test_what_removing_a_signature_would_drop_is_refused(self):
        def appended(app):
            with (app / HELPER).open("ab") as file:
                file.write(b"HIDDEN")

        def between_architectures(app):
            # İlk dilimin başlığı ile kodu arasındaki boşluk / The gap between the fat header and the first slice
            with (app / HELPER).open("r+b") as file:
                file.seek(1024)
                file.write(b"HIDDEN")

        def in_signature_folder(app):
            (app / "Contents/_CodeSignature/added").write_text("x\n")

        def in_signature_folder_of_data(app):
            (app / DATA / "Contents/_CodeSignature/added").write_text("x\n")

        def unsigned_code(app):
            run("codesign", "--remove-signature", str(app / HELPER))

        message = "code without a valid signature"
        self.assert_refused((
            ("data after the signature", message, {"after": appended}),
            ("data between the architectures", message, {"after": between_architectures}),
            ("file in the signature folder", message, {"after": in_signature_folder}),
            ("file in the signature folder of a bundle without code", message, {"after": in_signature_folder_of_data}),
            ("changed code, not signed again", message, {"after": lambda app: self.change_byte(app / HELPER)}),
            ("code without a signature", message, {"after": unsigned_code}),
            ("one architecture without a signature", message,
             {"after": lambda app: self.sign_one_architecture(app / HELPER)}),
        ))

    def tool(self, name, body):
        """Sistem aracının önüne geçen bir sahtesi / A stand-in ahead of the system tool"""
        path = self.folder / name
        path.write_text(f"#!/bin/bash\n{body}\n")
        path.chmod(0o755)
        return f"{self.folder}:{os.environ['PATH']}"

    def test_failing_step_never_passes(self):
        """Aracın her adımı bozulabilir; hiçbiri başarıyla ya da "aynı değil" kararıyla bitmez
        Any step of the tool may fail; none of them ends in success or in the verdict "not the same\""""
        archive = self.signed()
        path = self.tool(
            "codesign",
            'for argument; do [ "$argument" != "$BROKEN" ] || exit 1; '
            '[ "$argument" != "$SKIPPED" ] || exit 0; done\n'
            'exec /usr/bin/codesign "$@"',
        )
        for broken, skipped, message in (
            ("--display", "", "no signature details"),
            ("--entitlements", "", "the entitlements of"),
            ("--der", "", "the entitlements of"),
            ("--remove-signature", "", "could not be removed"),
            ("", "--remove-signature", "could not be signed again"),
            ("--sign", "", "could not be signed again"),
        ):
            with self.subTest(broken=broken, skipped=skipped):
                result = self.verify(archive, PATH=path, BROKEN=broken, SKIPPED=skipped)
                self.assert_result(result, 2, message)
        # Yalnızca başarısız bir denetim karardır / Only a failed check is a verdict
        path = self.tool(
            "codesign",
            'if [ "$1" = --verify ]; then echo "$SAYS" >&2; [ "$ENDS" != killed ] || kill -KILL $$; exit "$ENDS"; fi\n'
            'exec /usr/bin/codesign "$@"',
        )
        refused, unchecked = "NOT the same: code without a valid signature", "could not be checked"
        for name, ends, says, code, message in (
            ("failed check", "1", "a sealed resource is missing or invalid", 1, refused),
            ("usage", "2", "Usage: codesign", 2, unchecked),
            ("unknown option", "1", "codesign: unrecognized option `--strict'", 2, "does not know"),
            ("unknown value", "1", "invalid strict option - x", 2, "does not know"),
            ("tool missing", "127", "codesign: command not found", 2, unchecked),
            ("killed", "killed", "", 2, unchecked),
        ):
            with self.subTest(name):
                self.assert_result(self.verify(archive, PATH=path, ENDS=ends, SAYS=says), code, message)
        (self.folder / "codesign").unlink()
        self.assert_result(self.verify(self.folder / "missing.zip"), 2, "could not be unpacked")

        # `diff` 2 ile çıkarsa bu bir karar değildir; kimsenin karşılamadığı bir hata da sayılmaz
        # An exit code 2 of `diff` is not a verdict; nor is an error that nothing handles
        for name, body, message in (
            ("mktemp", "exit 1", "no temporary folder"),
            ("diff", "exit 2", "diff failed"),
            ("sed", "exit 1", ""),
        ):
            with self.subTest(name):
                try:
                    self.assert_result(self.verify(archive, PATH=self.tool(name, body)), 2, message)
                finally:
                    # Sonraki durumu etkilemesin / It must not reach into the next case
                    (self.folder / name).unlink()

    def test_signals_keep_their_code(self):
        archive = self.signed()
        waiting = self.folder / "waiting"
        path = self.tool("codesign", f"echo > '{waiting}'\nexec sleep {LIMIT}")
        for number, code in ((signal.SIGINT, 130), (signal.SIGTERM, 143), (signal.SIGHUP, 129)):
            with self.subTest(signal=number.name):
                waiting.unlink(missing_ok=True)
                process = subprocess.Popen(
                    ["bash", str(ROOT / "scripts/verify-release.sh"), str(archive), str(self.unsigned)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
                    env={**os.environ, "PATH": path},
                    # Arka planda koşan testin "yok say" ayarı geçmesin / The ignored signals of the tests do not pass on
                    preexec_fn=lambda: [signal.signal(n, signal.SIG_DFL) for n in (signal.SIGINT, signal.SIGHUP)],
                )
                deadline = time.monotonic() + LIMIT
                while not waiting.exists() and time.monotonic() < deadline:
                    time.sleep(0.02)
                os.killpg(process.pid, number)
                self.assertEqual(process.wait(timeout=LIMIT), code)


if __name__ == "__main__":
    unittest.main()
