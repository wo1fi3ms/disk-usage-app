"""Sürüm bilgisi, etiket denetimi ve iş akışlarının testleri. İş akışı adımları, YAML'daki
hâlleriyle ve sahte `gh` ile çalıştırılır; ağ, sır ve gerçek depo kullanılmaz.
Tests of the release facts, the tag checks and the workflows. Workflow steps run exactly as they
stand in the YAML, against a stand-in `gh`; no network, secret or real repository is used.
"""

import functools
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import code_order
import release_info

ROOT = Path(__file__).resolve().parent.parent
WORKFLOWS = ROOT / ".github/workflows"
SETTINGS = """
// Açıklama / Comment
PRODUCT_NAME = Sample
RELEASE_SLUG = sample-app // not
RELEASE_OWNER = someone
PRODUCT_BUNDLE_IDENTIFIER = org.example.sample
MARKETING_VERSION = 1.2.3
MACOSX_DEPLOYMENT_TARGET = 15.0
"""
GIT_ENVIRONMENT = {
    **os.environ,
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_CONFIG_SYSTEM": os.devnull,
    "GIT_AUTHOR_NAME": "test",
    "GIT_COMMITTER_NAME": "test",
    "GIT_AUTHOR_EMAIL": "test" + "@users.noreply.github.com",
    "GIT_COMMITTER_EMAIL": "test" + "@users.noreply.github.com",
}


def git(folder, *arguments):
    return subprocess.run(
        ["git", "-C", str(folder), *arguments],
        check=True, capture_output=True, text=True, env=GIT_ENVIRONMENT,
    ).stdout.strip()


class TemporaryFolderTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()


class ReleaseFactsTests(unittest.TestCase):
    def facts(self, tag=None, text=SETTINGS):
        return release_info.release_facts(release_info.read_settings(text), tag)

    def test_stable_and_pre_release(self):
        stable = self.facts("v1.2.3")
        self.assertEqual(stable["prerelease"], "false")
        self.assertEqual(stable["signed_archive"], "sample-app-1.2.3.zip")
        candidate = self.facts("v1.2.3-rc.4")
        self.assertEqual(candidate["prerelease"], "true")
        self.assertEqual(candidate["app_version"], "1.2.3")
        self.assertEqual(candidate["unsigned_archive"], "sample-app-1.2.3-rc.4-unsigned.zip")

    def test_refused_tags(self):
        for tag in (
            "1.2.3", "v1.2", "v1.2.3.4", "v01.2.3", "v1.2.3-rc", "v1.2.3-rc.0", "v1.2.3-beta.1",
            "v1.2.3\n", "v1.2.3 ", "v1.2.3;id", "v1.2.3-rc.1$(id)", "V1.2.3", "v１.2.3",
        ):
            with self.subTest(tag=tag), self.assertRaisesRegex(release_info.ReleaseError, "look like"):
                self.facts(tag)

    def test_version_of_the_app_must_match(self):
        for tag in ("v1.2.4", "v1.2.4-rc.1"):
            with self.assertRaisesRegex(release_info.ReleaseError, "does not match the app version"):
                self.facts(tag)

    def test_settings_are_kept_narrow(self):
        for old, new in (
            ("= Sample", "= Sam/ple"), ("= sample-app", "= ../x"), ("= sample-app", '= "$(id)"'),
            ("RELEASE_SLUG", "OTHER"), ("= 1.2.3", "= 1.2"),
        ):
            with self.subTest(new=new), self.assertRaisesRegex(release_info.ReleaseError, "not valid"):
                self.facts(text=SETTINGS.replace(old, new, 1))
        with self.assertRaisesRegex(release_info.ReleaseError, "set twice"):
            self.facts(text=SETTINGS + "MARKETING_VERSION = 9.9.9\n")

    def test_slug_is_the_repository_name(self):
        release_info.check_repository(self.facts(), "someone/sample-app")
        for other in ["someone/other", "another/sample-app", "sample-app", "someone/sample-app/x"]:
            with self.subTest(other=other), self.assertRaises(release_info.ReleaseError):
                release_info.check_repository(self.facts(), other)

    def test_settings_of_this_repository(self):
        text = (ROOT / release_info.CONFIG).read_text(encoding="utf-8")
        self.assertTrue(self.facts(text=text)["name"])


class CommitTests(TemporaryFolderTest):
    def setUp(self):
        super().setUp()
        git(self.folder, "init", "--quiet", "--initial-branch=main")
        self.commit("first")

    def commit(self, message):
        git(self.folder, "commit", "--quiet", "--allow-empty", "--message", message)

    def check(self, tag="v1.2.3"):
        release_info.check_commit(self.folder, tag, "main")

    def test_commit_on_main(self):
        git(self.folder, "tag", "v1.2.3")
        self.check()
        # Etiketten sonra main ilerleyebilir / main may move on after the tag
        self.commit("second")
        git(self.folder, "checkout", "--quiet", "v1.2.3")
        self.check()

    def test_annotated_tag(self):
        git(self.folder, "tag", "--annotate", "--message", "x", "v1.2.3")
        self.check()

    def test_commit_outside_main_is_refused(self):
        git(self.folder, "checkout", "--quiet", "-b", "feature")
        self.commit("not merged")
        git(self.folder, "tag", "v1.2.3")
        with self.assertRaisesRegex(release_info.ReleaseError, "not on the main branch"):
            self.check()

    def test_other_checkout_or_missing_tag_is_refused(self):
        with self.assertRaisesRegex(release_info.ReleaseError, "not in this checkout"):
            self.check()
        git(self.folder, "tag", "v1.2.3")
        self.commit("second")
        with self.assertRaisesRegex(release_info.ReleaseError, "not at the commit"):
            self.check()

    def test_missing_main_is_refused(self):
        git(self.folder, "tag", "v1.2.3")
        with self.assertRaisesRegex(release_info.ReleaseError, "main branch is not"):
            release_info.check_commit(self.folder, "v1.2.3", "refs/remotes/origin/main")


class CodeOrderTests(TemporaryFolderTest):
    MACH_O = bytes.fromhex("cafebabe") + b"\0" * 8

    def bundle(self, path, executable):
        path = self.folder / path
        (path / "Contents/MacOS").mkdir(parents=True)
        (path / "Contents/Info.plist").write_text(
            '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key>'
            f"<string>{executable}</string></dict></plist>"
        )
        (path / "Contents/MacOS" / executable).write_bytes(self.MACH_O)
        return path

    def test_innermost_first(self):
        app = self.bundle("A.app", "A")
        (app / "Contents/MacOS/helper").write_bytes(self.MACH_O)
        (app / "Contents/Resources").mkdir()
        (app / "Contents/Resources/text").write_text("text")
        inner = self.bundle("A.app/Contents/Library/B.app", "B")
        (inner / "Contents/MacOS/tool").write_bytes(self.MACH_O)
        self.assertEqual(
            code_order.code_in(app),
            [inner / "Contents/MacOS/tool", inner, app / "Contents/MacOS/helper", app],
        )

    def test_refusals(self):
        app = self.bundle("A.app", "A")
        (app / "Contents/link").symlink_to("/etc/hosts")
        with self.assertRaisesRegex(code_order.BundleError, "leaves the app"):
            code_order.code_in(app)
        (app / "Contents/link").unlink()
        (app / "Contents/X.framework").mkdir()
        with self.assertRaisesRegex(code_order.BundleError, "frameworks"):
            code_order.code_in(app)
        with self.assertRaisesRegex(code_order.BundleError, "not an app"):
            code_order.code_in(self.folder)


@functools.lru_cache
def workflow(name):
    """YAML, macOS'ta ve GitHub'ın Ubuntu imajında hazır gelen Ruby ile okunur.
    The YAML is read with Ruby, which macOS and GitHub's Ubuntu image already have."""
    script = "print JSON.dump(YAML.load(File.read(ARGV[0])))"
    output = subprocess.run(
        ["ruby", "-E", "UTF-8:UTF-8", "-ryaml", "-rjson", "-e", script, str(WORKFLOWS / name)],
        check=True, capture_output=True, text=True,
    ).stdout
    return json.loads(output)


class WorkflowRulesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.all = {path.name: workflow(path.name) for path in WORKFLOWS.glob("*.yml")}

    def jobs(self):
        for name, content in self.all.items():
            for job, body in content["jobs"].items():
                yield f"{name}: {job}", body

    def test_every_workflow(self):
        for name, content in self.all.items():
            with self.subTest(name):
                self.assertEqual(content["permissions"], {})
                self.assertIn("concurrency", content)
                # Ruby `on` anahtarını doğru değeri olarak okur / Ruby reads the key `on` as true
                self.assertNotIn("pull_request_target", content["true"])

    def test_every_job(self):
        for name, job in self.jobs():
            with self.subTest(name):
                self.assertIn("timeout-minutes", job)
                self.assertNotIn("self-hosted", str(job["runs-on"]))
                for step in job["steps"]:
                    # Etiket ya da release adı komuta metin olarak girmemeli
                    # A tag or release name must never enter a command as text
                    self.assertNotIn("${{", step.get("run", ""))
                    if "uses" in step:
                        self.assertRegex(step["uses"], r"^actions/[a-z-]+@[0-9a-f]{40}$")

    def test_pipefail_is_on(self):
        for name in ("release.yml", "homebrew.yml"):
            self.assertEqual(self.all[name]["defaults"]["run"]["shell"], "bash")

    def test_code_of_the_repository_never_meets_a_secret_or_write_access(self):
        for name, job in self.jobs():
            checkouts = [s for s in job["steps"] if "actions/checkout" in s.get("uses", "")]
            own_code = any("repository" not in step["with"] for step in checkouts)
            if own_code:
                with self.subTest(name):
                    self.assertNotIn("secrets.", json.dumps(job))
                    self.assertNotIn("github.token", json.dumps(job))
                    self.assertEqual(job["permissions"], {"contents": "read"})
                    self.assertNotIn("environment", job)
                    for step in checkouts:
                        self.assertIs(step["with"]["persist-credentials"], False)

    def test_secrets_only_in_the_cask_job(self):
        for name, job in self.jobs():
            if "secrets." in json.dumps(job):
                self.assertEqual(name, "homebrew.yml: cask")
                self.assertEqual(job["environment"], "release")

    def test_release_is_only_drafted(self):
        content = (WORKFLOWS / "release.yml").read_text(encoding="utf-8")
        self.assertIn("--draft", content)
        self.assertNotIn("draft=false", content)
        self.assertNotIn("secrets.", content)
        steps = self.all["release.yml"]["jobs"]["draft"]["steps"]
        names = [step.get("name") or step["uses"].split("@")[0] for step in steps]
        self.assertLess(names.index("Verify the digest"), names.index("actions/attest"))


class ShellSyntaxTests(unittest.TestCase):
    def test_scripts_and_steps(self):
        steps = [
            step["run"]
            for path in WORKFLOWS.glob("*.yml")
            for job in workflow(path.name)["jobs"].values()
            for step in job["steps"] if "run" in step
        ]
        scripts = [p.read_text(encoding="utf-8") for p in (ROOT / "scripts").glob("*.sh")]
        for text in steps + scripts:
            result = subprocess.run(["bash", "-n"], input=text, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)

    @unittest.skipUnless(shutil.which("shellcheck"), "shellcheck is not installed")
    def test_shellcheck(self):
        names = ["package-app.sh", "check-signed-zip.sh", "sign-release.sh", "verify-release.sh"]
        result = subprocess.run(
            ["shellcheck", "--severity=error", *(str(ROOT / "scripts" / name) for name in names)],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stdout)


class StepTest(TemporaryFolderTest):
    """Bir iş akışı adımını GitHub'ın kullandığı kabuk seçenekleriyle çalıştırır.
    Runs one workflow step with the shell options GitHub uses."""

    def setUp(self):
        super().setUp()
        self.tools = self.folder / "tools"
        self.tools.mkdir()
        self.work = self.folder / "work"
        self.work.mkdir()
        self.log = self.folder / "gh.log"

    def gh(self, output):
        tool = self.tools / "gh"
        (self.folder / "gh.out").write_text(output)
        tool.write_text(
            f"#!/bin/bash\nprintf '%s\\n' \"$*\" >> '{self.log}'\n"
            f"if [ \"$1\" = api ]; then cat '{self.folder}/gh.out'; fi\n"
            "if [ \"$1 $2\" = 'release download' ]; then for file; do :; done; printf archive > \"$file\"; fi\n"
            f"if [ \"$1\" = attestation ]; then [ ! -e '{self.folder}/other-build' ]; fi\n"
        )
        tool.chmod(0o755)

    def run_step(self, file, job, name, directory=None, **environment):
        steps = workflow(file)["jobs"][job]["steps"]
        script = next(step["run"] for step in steps if step.get("name") == name)
        output = self.folder / "output"
        output.write_text("")
        result = subprocess.run(
            ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script],
            cwd=directory or self.work, capture_output=True, text=True,
            env={
                **GIT_ENVIRONMENT, "PATH": f"{self.tools}:{os.environ['PATH']}",
                "GITHUB_OUTPUT": str(output), "GITHUB_REPOSITORY": "someone/sample-app",
                "GITHUB_SHA": "c" * 40, "RUNNER_TEMP": str(self.folder), **environment,
            },
        )
        result.values = dict(line.split("=", 1) for line in output.read_text().splitlines())
        return result

    def calls(self):
        return self.log.read_text() if self.log.exists() else ""


class DraftStepTests(StepTest):
    ARCHIVE = "sample-app-1.2.3-unsigned.zip"

    def step(self, name, **changes):
        content = b"archive"
        (self.work / "dist").mkdir(exist_ok=True)
        (self.work / "dist" / self.ARCHIVE).write_bytes(content)
        environment = {"TAG": "v1.2.3", "ARCHIVE": self.ARCHIVE, "SHA256": hashlib.sha256(content).hexdigest()}
        return self.run_step("release.yml", "draft", name, **{**environment, **changes})

    def test_values_of_earlier_jobs(self):
        self.assertEqual(self.step("Check the values").returncode, 0)
        for change in (
            {"TAG": "v1.2.3;id"}, {"TAG": "v1.2.3\nv1.2.3"}, {"ARCHIVE": "../x-1.2.3-unsigned.zip"},
            {"ARCHIVE": "sample-app-1.2.4-unsigned.zip"}, {"SHA256": "0" * 63}, {"SHA256": ""},
        ):
            with self.subTest(change):
                self.assertNotEqual(self.step("Check the values", **change).returncode, 0)

    def test_digest(self):
        self.assertEqual(self.step("Verify the digest").returncode, 0)
        self.assertNotEqual(self.step("Verify the digest", SHA256="0" * 64).returncode, 0)
        (self.work / "dist/extra").write_text("x")
        self.assertNotEqual(self.step("Verify the digest").returncode, 0)

    def test_build_machine(self):
        name = "Require a build machine of GitHub"
        self.gh("0 GitHub Actions\n")
        self.assertEqual(self.step(name, GITHUB_RUN_ID="5").returncode, 0)
        for answer in ("1 Default\n", "0 GitHub Actions\n1 Default\n", ""):
            with self.subTest(answer):
                self.gh(answer)
                self.assertNotEqual(self.step(name, GITHUB_RUN_ID="5").returncode, 0)
        # Adımın aradığı ad, derleme işinin adıdır / The name the step looks for is that of the build job
        self.assertEqual(workflow("release.yml")["jobs"]["build"]["name"], "Test and build")

    def test_draft(self):
        self.gh("")
        self.assertEqual(self.step("Create the draft release").returncode, 0)
        create = self.calls().splitlines()[-1]
        self.assertIn(f"release create v1.2.3 dist/{self.ARCHIVE}", create)
        self.assertIn("--verify-tag --draft", create)
        self.assertNotIn("--prerelease", create)

    def test_draft_of_a_pre_release(self):
        self.gh("")
        self.step("Create the draft release", TAG="v1.2.3-rc.1")
        self.assertIn("--prerelease", self.calls())

    def test_second_release_for_a_tag_is_refused(self):
        self.gh("123\n")
        self.assertNotEqual(self.step("Create the draft release").returncode, 0)
        self.assertNotIn("release create", self.calls())


class CaskStepTests(StepTest):
    CASK = 'cask "sample-app" do\n  version "1.0.0"\n  sha256 "{}"\n\n  url "https://x/v#{{version}}"\nend\n'.format("0" * 64)

    def setUp(self):
        super().setUp()
        self.remote = self.folder / "remote.git"
        seed = self.folder / "seed"
        seed.mkdir()
        git(seed, "init", "--quiet", "--initial-branch=main")
        (seed / "Casks").mkdir()
        (seed / "Casks/sample-app.rb").write_text(self.CASK)
        git(seed, "add", "--all")
        git(seed, "commit", "--quiet", "--message", "seed")
        git(self.folder, "clone", "--quiet", "--bare", str(seed), str(self.remote))
        self.tap = self.work / "tap"
        git(self.folder, "clone", "--quiet", str(self.remote), str(self.tap))

    def step(self, name, **changes):
        environment = {
            "SLUG": "sample-app", "VERSION": "1.2.3", "TAG": "v1.2.3", "SHA256": "a" * 64,
            "DRY_RUN": "false", "PRERELEASE": "false", "HAS_KEY": "true",
        }
        directory = self.work if name == "Check the values" else self.tap
        return self.run_step("homebrew.yml", "cask", name, directory, **{**environment, **changes})

    def published(self):
        return git(self.remote, "show", "main:Casks/sample-app.rb")

    def update(self, **changes):
        rewrite = self.step("Rewrite version and digest", **changes)
        self.assertEqual(rewrite.returncode, 0, rewrite.stderr + rewrite.stdout)
        return self.step("Commit and push", **changes)

    def test_update_changes_two_lines(self):
        self.assertEqual(self.update().returncode, 0)
        expected = self.CASK.replace("1.0.0", "1.2.3").replace("0" * 64, "a" * 64)
        self.assertEqual(self.published(), expected.strip())
        # İkinci koşu değişiklik bulmaz / A second run finds nothing to change
        self.assertEqual(self.update().returncode, 0)
        self.assertEqual(git(self.remote, "rev-list", "--count", "main"), "2")

    def test_dry_run_pushes_nothing(self):
        result = self.update(DRY_RUN="true", TAG="v1.2.3-rc.1", VERSION="1.2.3-rc.1", PRERELEASE="true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.published(), self.CASK.strip())

    def test_pre_release_never_reaches_the_cask(self):
        for changes in (
            {"TAG": "v1.2.3-rc.1"}, {"PRERELEASE": "true"}, {"PRERELEASE": ""},
        ):
            with self.subTest(changes):
                self.assertNotEqual(self.update(**changes).returncode, 0)
                self.assertEqual(self.published(), self.CASK.strip())
        # Beklenmeyen bir DRY_RUN değeri push etmez / An unexpected DRY_RUN value does not push
        self.update(DRY_RUN="")
        self.assertEqual(self.published(), self.CASK.strip())

    def test_older_version_is_refused(self):
        cask = self.tap / "Casks/sample-app.rb"
        for current, accepted in (("1.10.0", False), ("1.2.4", False), ("1.2.3", True), ("1.2.2", True)):
            with self.subTest(current):
                cask.write_text(self.CASK.replace("1.0.0", current))
                result = self.step("Rewrite version and digest")
                self.assertEqual(result.returncode == 0, accepted, result.stdout)

    def test_unexpected_cask_is_refused(self):
        cask = self.tap / "Casks/sample-app.rb"
        cask.write_text(self.CASK.replace("  url", '  version "9"\n  url'))
        self.assertNotEqual(self.step("Rewrite version and digest").returncode, 0)
        cask.unlink()
        self.assertNotEqual(self.step("Rewrite version and digest").returncode, 0)
        self.assertEqual(self.step("Rewrite version and digest", DRY_RUN="true").returncode, 0)

    def test_values(self):
        self.assertEqual(self.step("Check the values").returncode, 0)
        for change in (
            {"SLUG": "../x"}, {"SLUG": ""}, {"VERSION": "1.2.4"}, {"SHA256": 'a"; system "id'}, {"HAS_KEY": "false"},
        ):
            with self.subTest(change):
                self.assertNotEqual(self.step("Check the values", **change).returncode, 0)


class PreReleaseStepTests(StepTest):
    def step(self, tag, flag, dry_run="false"):
        self.gh(flag + "\n")
        name = "Stable, pre-release or neither"
        return self.run_step("homebrew.yml", "check", name, TAG=tag, DRY_RUN=dry_run)

    def test_stable(self):
        self.assertEqual(self.step("v1.2.3", "false").values, {"prerelease": "false", "update": "true"})

    def test_pre_release_is_skipped_without_an_error(self):
        for tag, flag in (("v1.2.3-rc.1", "true"), ("v1.2.3-rc.1", "false"), ("v1.2.3", "true")):
            with self.subTest(tag=tag, flag=flag):
                result = self.step(tag, flag)
                self.assertEqual(result.returncode, 0)
                self.assertEqual(result.values, {"prerelease": "true", "update": "false"})

    def test_pre_release_can_be_tried(self):
        result = self.step("v1.2.3-rc.1", "true", dry_run="true")
        self.assertEqual(result.values, {"prerelease": "true", "update": "true"})

    def test_attested_build(self):
        self.gh("c" * 40 + "\n")
        name = "Build attested for this tag"
        result = self.run_step("homebrew.yml", "check", name, TAG="v1.2.3")
        self.assertEqual(result.values, {"sha256": hashlib.sha256(b"archive").hexdigest()})
        self.assertIn("--pattern sample-app-1.2.3-unsigned.zip", self.calls())
        self.assertIn(f"release.yml@refs/tags/v1.2.3 --source-ref refs/tags/v1.2.3 --source-digest {'c' * 40}", self.calls())
        (self.folder / "other-build").touch()
        self.assertNotEqual(self.run_step("homebrew.yml", "check", name, TAG="v1.2.3").returncode, 0)

    def test_other_tags_are_an_error(self):
        for tag in ("nightly", "v1.2.3$(id)", ""):
            self.assertNotEqual(self.step(tag, "false").returncode, 0)


if __name__ == "__main__":
    unittest.main()
