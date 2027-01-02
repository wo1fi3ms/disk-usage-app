"""Paket ve yetki denetimlerinin testleri. Hiçbir şey çalıştırılmaz ya da kaydedilmez.
Tests for the checks of the bundle and of privileged calls. Nothing is run or registered.
"""

import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import check_bundle
import check_privileges
import release_info

ROOT = Path(__file__).resolve().parent.parent
FACTS = {"name": "Sample", "bundle_id": "org.example.sample"}
LIST = "Contents/Library/LaunchDaemons/org.example.sample.helper.plist"
HELPER = "Contents/MacOS/SampleHelper"


class BundleTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.app = Path(folder.name).resolve() / "Sample.app"
        for name, is_program in check_bundle.expected_files(FACTS).items():
            self.write(name, mode=0o755 if is_program else 0o644)
        self.set_list(check_bundle.expected_list(FACTS))

    def write(self, name, mode=0o644):
        path = self.app / name
        path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
        path.write_text("text\n")
        path.chmod(mode)

    def set_list(self, values):
        (self.app / LIST).write_bytes(plistlib.dumps(values))

    def problems(self, stapled=False):
        return [
            *check_bundle.file_problems(self.app, FACTS, stapled),
            *check_bundle.list_problems(self.app, FACTS),
        ]

    def assert_refused(self, message):
        found = self.problems()
        self.assertEqual(len(found), 1, found)
        self.assertIn(message, found[0])

    def test_exact_bundle_passes(self):
        self.assertEqual(self.problems(), [])
        self.assertEqual(self.problems(stapled=True), [])
        self.write("Contents/CodeResources")
        self.assertEqual(self.problems(stapled=True), [])
        self.assert_refused("unexpected file: 'Contents/CodeResources'")

    def test_extra_things_are_refused(self):
        for name in ("Contents/MacOS/extra", "Contents/Library/LaunchDaemons/other.plist", "Contents/.hidden"):
            with self.subTest(name):
                self.write(name)
                self.assert_refused(f"unexpected file: {name!r}")
                (self.app / name).unlink()
        (self.app / "Contents/PlugIns").mkdir()
        self.assert_refused("unexpected folder: 'Contents/PlugIns'")
        (self.app / "Contents/PlugIns").rmdir()
        (self.app / "Contents/link").symlink_to("PkgInfo")
        self.assert_refused("not a regular file: 'Contents/link'")

    def test_missing_or_replaced_helper_is_refused(self):
        (self.app / HELPER).unlink()
        self.assert_refused(f"missing file: {HELPER}")
        (self.app / HELPER).symlink_to("Sample")
        self.assertIn(f"not a regular file: {HELPER!r}", self.problems())

    def test_permissions(self):
        for mode, message in ((0o644, "not executable"), (0o4755, "permissions 4755"), (0o775, "permissions 775")):
            with self.subTest(oct(mode)):
                (self.app / HELPER).chmod(mode)
                self.assert_refused(message)
        (self.app / HELPER).chmod(0o755)
        (self.app / "Contents/PkgInfo").chmod(0o755)
        self.assert_refused("executable: Contents/PkgInfo")
        (self.app / "Contents/PkgInfo").chmod(0o644)
        (self.app / "Contents/MacOS").chmod(0o777)
        self.assert_refused("permissions 777")

    def test_launchd_list_is_exact(self):
        good = check_bundle.expected_list(FACTS)
        for name, change in (
            ("starts at boot", {"RunAtLoad": True}), ("stays", {"KeepAlive": True}),
            ("another program", {"BundleProgram": "Contents/MacOS/Sample"}),
            ("another label", {"Label": "org.example.other.helper"}),
            ("another service", {"MachServices": {"org.example.other": True}}),
            ("arguments", {"ProgramArguments": ["/bin/sh"]}),
            ("environment", {"EnvironmentVariables": {"A": "1"}}),
        ):
            with self.subTest(name):
                self.set_list({**good, **change})
                self.assert_refused("launchd list")
        (self.app / LIST).write_text("not a list")
        self.assert_refused("launchd list")

    @unittest.skipUnless(sys.platform == "darwin", "signatures exist on macOS only")
    def test_code(self):
        (self.app / "Contents/Info.plist").write_bytes(
            plistlib.dumps({"CFBundleExecutable": "Sample", "CFBundleIdentifier": "org.example.sample"})
        )
        shutil.rmtree(self.app / "Contents/_CodeSignature")
        source = self.app.parent / "main.c"
        source.write_text("int main(void) { return 0; }\n")
        rights = self.app.parent / "rights.plist"
        rights.write_bytes(plistlib.dumps({"com.apple.security.cs.debugger": True}))

        def found(identifier="org.example.sample.helper", options=(), links=(), store=False):
            """`links` yalnızca x86_64 diliminde / `links` in the x86_64 slice only"""
            for program in ("Sample",) if store else ("Sample", "SampleHelper"):
                slices = []
                for architecture, extra in (("arm64", ()), ("x86_64", links)):
                    slices.append(str(self.app.parent / architecture))
                    command = ["clang", "-arch", architecture, "-o", slices[-1], str(source), *extra]
                    subprocess.run(command, check=True, capture_output=True)
                command = ["lipo", "-create", *slices, "-output", str(self.app / "Contents/MacOS" / program)]
                subprocess.run(command, check=True, capture_output=True)
            for item, arguments in (
                (self.app / HELPER, ["--identifier", identifier, *options]), (self.app, [])
            )[store:]:
                command = ["codesign", "--force", "--sign", "-", *arguments, str(item)]
                subprocess.run(command, check=True, capture_output=True)
            return check_bundle.problems(self.app, FACTS, store=store)

        self.assertEqual(found(), [])
        self.assertEqual(
            found(identifier="org.example.other"),
            [
                f"the helper is signed with another identifier than org.example.sample.helper ({name})"
                for name in ("x86_64", "arm64")
            ],
        )
        self.assertEqual(
            found(options=["--entitlements", str(rights)]),
            [f"unexpected entitlements: the helper ({name})" for name in ("x86_64", "arm64")],
        )
        for framework in ("AppKit", "ServiceManagement"):
            with self.subTest(framework):
                links = ["-Wl,-needed_framework," + framework]
                self.assertTrue(any(framework in line for line in found(links=links)))

        # Mağaza paketi / The bundle for the store
        self.assertIn(f"unexpected file: {HELPER!r}", check_bundle.problems(self.app, FACTS, store=True))
        shutil.rmtree(self.app / "Contents/Library")
        (self.app / HELPER).unlink()
        self.assertEqual(found(store=True), [])
        self.assertEqual(
            found(store=True, links=["-Wl,-needed_framework,ServiceManagement"]),
            ["the store app links ServiceManagement"],
        )
        source.write_text('const char *name = "AdminScanClient";\nint main(void) { return !name; }\n')
        self.assertEqual(found(store=True), ["the store app holds code of the administrator scan"])


class OneSourceOfIdentityTests(unittest.TestCase):
    """Kimlik yalnızca `Config/App.xcconfig` içinde yazılıdır; gerisi ondan türer
    The identity is spelled out only in `Config/App.xcconfig`; the rest is derived from it"""

    def test_identifier_is_written_once(self):
        facts = release_info.read_settings((ROOT / release_info.CONFIG).read_text(encoding="utf-8"))
        found = []
        for name in check_bundle_sources():
            text = (ROOT / name).read_text(encoding="utf-8")
            # Ekran çizme aracının kendi kimliği vardır / The tool that renders screens has an identifier of its own
            if facts["bundle_id"] in text.replace(facts["bundle_id"] + ".render-screens", ""):
                found.append(name)
        self.assertEqual(found, [])

    def test_suffix_is_the_same_everywhere(self):
        suffix = check_bundle.HELPER_SUFFIX
        for name, text in (
            ("Packages/Core/Sources/AdminScanLink/CodeIdentity.swift", f'static let suffix = "{suffix}"'),
            ("App.xcodeproj/project.pbxproj", f'PRODUCT_BUNDLE_IDENTIFIER = "$(inherited){suffix}"'),
            ("App.xcodeproj/project.pbxproj", 'PRODUCT_NAME = "$(inherited)Helper"'),
            ("scripts/write_launchd_plist.sh", f'label="$app{suffix}"'),
            ("scripts/check-signed-zip.sh", f'identifier="$(fact bundle_id){suffix}"'),
        ):
            with self.subTest(name):
                self.assertIn(text, (ROOT / name).read_text(encoding="utf-8"))

    def test_written_list_is_the_expected_one(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "org.example.sample.helper.plist"
            environment = {
                **os.environ, "SCRIPT_OUTPUT_FILE_0": str(output), "ADMIN_SCAN": "YES",
                "PRODUCT_BUNDLE_IDENTIFIER": "org.example.sample", "PRODUCT_NAME": "Sample",
            }
            script = ["bash", str(ROOT / "scripts/write_launchd_plist.sh")]
            subprocess.run(script, check=True, env=environment)
            self.assertEqual(plistlib.loads(output.read_bytes()), check_bundle.expected_list(FACTS))
            # Mağaza derlemesinde liste yoktur, eskisi de kalmaz / A store build has no list, nor an old one
            subprocess.run(script, check=True, env={**environment, "ADMIN_SCAN": "NO"})
            self.assertFalse(output.exists())
            other = {**environment, "SCRIPT_OUTPUT_FILE_0": str(Path(folder) / "other.plist")}
            self.assertEqual(subprocess.run(script, env=other, capture_output=True).returncode, 1)
            unclear = {**environment, "ADMIN_SCAN": "no"}
            self.assertEqual(subprocess.run(script, env=unclear, capture_output=True).returncode, 1)


def check_bundle_sources():
    folders = ("App/", "Helper/", "App.xcodeproj/", "Packages/", "scripts/", ".github/")
    for name in check_privileges.check_personal_data.repository_files(ROOT):
        if name.startswith(folders) and (ROOT / name).is_file():
            yield name


class PrivilegeTests(unittest.TestCase):
    TEST = "Packages/Core/Tests/AdminScanTests/A.swift"

    def rules(self, name, text):
        return [finding.split(": ", 1)[1] for finding in check_privileges.findings_in(name, text)]

    def test_this_repository(self):
        count, findings = check_privileges.scan(ROOT)
        self.assertGreater(count, 100)
        self.assertEqual(findings, [])

    def test_calls_outside_their_file_are_found(self):
        # Parçalardan kurulur ki bu dosya denetime takılmasın / Made of parts, so that this file passes
        for call in (
            "try SMApp" + "Service.daemon(plistName: name).register()", "SMJob" + "Bless(a, b, c, d)",
            "Authorization" + "CopyRights(a, &b, nil, [], nil)", "Authorization" + "ExecuteWithPrivileges(a)",
            "Authorization" + "Create(nil, nil, [], &a)", "Authorization" + "RightSet(a, b, c, d, e, f)",
            "let context = LA" + "Context()", "NSXPCConnection(mach" + "ServiceName: name)",
            'run("su' + 'do", "ls")', "launch" + "ctl bootstrap system a.plist", "osa" + "script -e x",
            "System" + "Authorization()", "System" + "Ticket()", "System" + "Daemon(propertyList: name)",
            "Helper" + "Process.run()", "Helper" + "Client()", "Helper" + "Registration()",
        ):
            for name in (self.TEST, "App/A.swift", "scripts/a.py", "Makefile", ".github/workflows/a.yml"):
                with self.subTest(call=call, name=name):
                    self.assertEqual(len(self.rules(name, call)), 1)

    def test_stand_ins_and_comments_pass(self):
        for name, text in (
            (self.TEST, "HelperClient(connect: connect, requirement: text)"),
            (self.TEST, "  /// `SMApp" + "Service.h`"),
            (self.TEST, 'NSError(domain: "SMAppServiceErrorDomain", code: 1)'),
            ("scripts/a.sh", "# su" + "do"),
        ):
            with self.subTest(text):
                self.assertEqual(self.rules(name, text), [])

    def test_every_rule_names_files_that_exist(self):
        for rule, _, files in check_privileges.RULES:
            for name in files:
                with self.subTest(rule=rule, name=name):
                    self.assertTrue((ROOT / name).is_file())


if __name__ == "__main__":
    unittest.main()
