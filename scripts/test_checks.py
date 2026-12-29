"""Denetim betiklerinin testleri. Örnekler çalışma anında parçalardan kurulur ki
bu dosyanın kendisi denetime takılmasın.
Tests for the check scripts. Samples are assembled from parts at run time so
that this file itself passes the check.
"""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import check_personal_data
import check_translations

PLANTED = {
    "e-mail address": "someone" + "@" + "example.com",
    "home directory path": "/Users" + "/someone/file",
    "private IP address": ".".join(["192", "168", "1", "20"]),
    "private key block": "-----BEGIN " + "PRIVATE KEY-----",
    "access token": "ghp_" + "a1" * 18,
    "assigned secret": "pass" + 'word = "' + "hunter2" * 2 + '"',
    "signing identity": "Developer ID " + "Application: Example",
    "signing team id": "DEVELOPMENT_TEAM" + " = " + "ABCDE12345",
    # Uydurma değerler / Synthetic values
    "phone number": "+90" + " 555 000 00 00",
    "national identity number": "100000" + "00146",
}

# Aynı kuralın gözden kaçabilecek biçimleri / Forms of a rule that are easy to miss
TEN = "ABCDE12345"
VARIANTS = [
    ("home directory path", "/Users" + "/\u00f6mer/file"),
    ("home directory path", "\\/Users" + "\\/someone\\/file"),
    ("home directory path", "C:" + "\\\\Users" + "\\\\someone"),
    ("private IPv6 address", ":".join(["fd12", "3456", "789a", "", "1"])),
    ("assigned secret", "let tok" + 'en: String = "' + "abcd1234" * 2 + '"'),
    ("assigned secret", "aws_sec" + 'ret_access_key = "' + "abcd1234" * 2 + '"'),
    ("assigned secret", "pass" + 'word = "Pa$$ w0rd 1234"'),
    ("app-specific password", "--pass" + "word " + "-".join(["abcd"] * 4)),
    ("signing team id", "DEVELOPMENT_TEAM" + "[sdk=macosx*] = " + TEN),
    ("signing team id", "--team" + "-id " + TEN),
    ("signing team id", "<key>team" + "ID</key>\n<string>" + TEN + "</string>"),
    ("signing identity", "iPhone " + "Developer: Example"),
    ("assigned secret", '<EnvironmentVariable\n key = "API_' + 'TOKEN"\n value = "' + "abcd1234" + '">'),
    ("assigned secret", "<key>pass" + "word</key>\n<string>" + "abcd1234" + "</string>"),
    ("assigned secret", '["--pass' + 'word", "' + "abcd1234" + '"]'),
    ("signing team id", '["--team' + '-id", "' + TEN + '"]'),
    ("signing team id", "team" + 'Id: "' + TEN + '"'),
    (
        "signing team id",
        "<key>com.apple.developer.team" + "-identifier</key>\n<string>" + TEN + "</string>",
    ),
    ("access token", "foo\0" + "ghp_" + "a1" * 18),
]

# Yalnızca ayar dosyalarında aranan biçimler / Forms searched in settings files only
SETTINGS_VARIANTS = [
    "API_" + "KEY=" + "abcd1234" * 2,
    "API_" + "KEY=" + "abcd1234" * 2 + " # comment",
    "- API_" + "KEY=" + "abcd1234" * 2,
    "- tok" + "en: " + "abcd1234" * 2,
]

ALLOWED = [
    "123+someone" + "@" + "users.noreply.github.com",
    "/Users" + "/Shared/file",
    "icon" + "@" + "2x.png",
    "127.0.0.1",
    "100000" + "00147",
]


class PersonalDataTests(unittest.TestCase):
    def repository(self, directory, files, tracked=False):
        root = Path(directory)
        subprocess.run(["git", "init", "-q", str(root)], check=True)
        for name, text in files.items():
            data = text if isinstance(text, bytes) else text.encode("utf-8")
            (root / name).write_bytes(data)
        if tracked:
            subprocess.run(["git", "-C", str(root), "add", "-f", *files], check=True)
        return root

    def scan(self, files, tracked=False):
        with tempfile.TemporaryDirectory() as directory:
            return check_personal_data.scan(self.repository(directory, files, tracked))[3]

    def run_script(self, files, delete=()):
        with tempfile.TemporaryDirectory() as directory:
            root = self.repository(directory, files, tracked=True)
            for name in delete:
                (root / name).unlink()
            command = [sys.executable, check_personal_data.__file__, str(root)]
            return subprocess.run(command, capture_output=True, text=True)

    def test_each_planted_sample_is_found(self):
        for rule, sample in [*PLANTED.items(), *VARIANTS]:
            with self.subTest(rule=rule, sample=sample):
                # Satır numarası biçime göre değişir / The line depends on the form
                found = [finding.split(": ", 1)[1] for finding in self.scan({"a.txt": sample})]
                self.assertEqual(found, [rule])

    def test_allowed_samples_pass(self):
        self.assertEqual(self.scan({"a.txt": "\n".join(ALLOWED)}), [])

    def test_private_patterns_file_is_used(self):
        files = {
            ".personal-data-patterns": "zzqq-private\n",
            ".gitignore": ".personal-data-patterns\n",
            "a.txt": "ZZQQ-private",
        }
        self.assertEqual(self.scan(files), ["a.txt:1: private pattern 1"])

    def test_utf16_text_is_read(self):
        data = PLANTED["e-mail address"].encode("utf-16")
        self.assertEqual(self.scan({"a.strings": data}), ["a.strings:1: e-mail address"])

    def test_unquoted_secret_in_settings_file(self):
        for sample in SETTINGS_VARIANTS:
            with self.subTest(sample=sample):
                self.assertEqual(self.scan({"a.env": sample}), ["a.env:1: unquoted secret"])

    def test_false_utf16_mark_does_not_hide_text(self):
        data = b"\xff\xfe\n" + PLANTED["e-mail address"].encode()
        self.assertEqual(self.scan({"a.txt": data}), ["a.txt:2: e-mail address"])

    def test_tracked_files_are_scanned(self):
        files = {"a.txt": PLANTED["e-mail address"]}
        self.assertEqual(self.scan(files, tracked=True), ["a.txt:1: e-mail address"])

    def test_tracked_patterns_file_fails(self):
        files = {".personal-data-patterns": "zzqq-private\n"}
        self.assertIn(
            ".personal-data-patterns: must not be tracked", self.scan(files, tracked=True)
        )

    def test_exit_code(self):
        self.assertEqual(self.run_script({"a.txt": "clean"}).returncode, 0)
        self.assertEqual(self.run_script({"a.txt": PLANTED["e-mail address"]}).returncode, 1)

    def test_reading_no_file_fails(self):
        result = self.run_script({"a.txt": "clean"}, delete=["a.txt"])
        self.assertEqual(result.returncode, 1)
        self.assertIn("skipped (not readable): a.txt", result.stdout)

    def test_file_name_is_not_printed(self):
        name = PLANTED["e-mail address"] + ".p12"
        findings = self.scan({name: PLANTED["access token"]})
        self.assertEqual(len(findings), 3)
        self.assertNotIn("someone", "".join(findings))


class TranslationTests(unittest.TestCase):
    def catalog(self, **localizations):
        return {"strings": {"Key": {"localizations": localizations}}}

    def unit(self, value, state="translated"):
        return {"stringUnit": {"state": state, "value": value}}

    def test_complete_entry_passes(self):
        catalog = self.catalog(en=self.unit("a"), tr=self.unit("b"))
        self.assertEqual(check_translations.missing_translations(catalog), [])

    def test_missing_and_unfinished_entries_fail(self):
        for turkish in (None, self.unit(""), self.unit("b", "needs_review")):
            with self.subTest(turkish=turkish):
                localizations = {"en": self.unit("a")}
                if turkish:
                    localizations["tr"] = turkish
                catalog = self.catalog(**localizations)
                self.assertEqual(
                    check_translations.missing_translations(catalog), ["tr: 'Key'"]
                )


if __name__ == "__main__":
    unittest.main()
