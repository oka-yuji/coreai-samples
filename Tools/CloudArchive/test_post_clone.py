import hashlib
import io
import os
import shutil
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "ci_scripts" / "ci_post_clone.sh"
PINS = ROOT / "ci_scripts" / "rust-toolchain.sha256"
DIST = "https://static.rust-lang.org/dist/2026-05-28/"
ARCHIVES = (
    "rustc-1.96.0-aarch64-apple-darwin",
    "cargo-1.96.0-aarch64-apple-darwin",
    "rust-std-1.96.0-aarch64-apple-darwin",
    "rust-std-1.96.0-aarch64-apple-ios",
)
ARCHIVE_SCOPE = {
    "CI_XCODE_SCHEME": "CoreAISamples-iOS",
    "CI_BUNDLE_ID": "com.coreai-samples.DemoApp.ios",
    "CI_TEAM_ID": "A1B2C3D4E5",
    "CI_BUILD_NUMBER": "7",
}
CLOUD_SCOPE = dict(ARCHIVE_SCOPE, CI_XCODE_CLOUD="TRUE", CI_TEAM_ID=None)
CLOUD_SIGNING = [
    "CODE_SIGN_STYLE = Automatic",
    "CODE_SIGN_IDENTITY = Apple Development",
    "CODE_SIGNING_ALLOWED[sdk=iphoneos*] = YES",
    "COREAI_IOS_BUILD_NUMBER = 7",
]
CLOUD_TEAM_NOTE = "CI_TEAM_ID is missing or not a 10-character team ID; Xcode Cloud automatic signing selects the team."
TEAM_MARKER = "q9z8y7x6"
UNUSABLE_TEAMS = (
    "Q9Z8Y7X6W",
    "Q9Z8Y7X6W5V",
    "q9z8y7x6w5",
    " Q9Z8Y7X6W5",
    "Q9Z8Y7X6W5\n",
    "Q9Z8Y7X6W5\nCODE_SIGNING_ALLOWED[sdk=iphoneos*] = NO",
    "$(Q9Z8Y7X6W5)",
    "Q9Z8Y7X6W5$(touch q9z8y7x6-injected)",
    "q9z8y7x6-w5aa-4c3b-9a7e-2b6c8d0e4f1a",
)
CURL = r"""#!/bin/bash
set -euo pipefail
output=""
url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) output="$2"; shift 2 ;;
    https://*) url="$1"; shift ;;
    *) shift ;;
  esac
done
printf '%s\n' "$url" >> "$FAKE_LOGS/curl.log"
cp "$FAKE_DIST/${url##*/}" "$output"
"""
INSTALL = r"""#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >> "$FAKE_LOGS/install.log"
prefix="${1#--prefix=}"
mkdir -p "$prefix"
cp -R "$(dirname "$0")/payload/." "$prefix/"
"""
PAYLOADS = {
    ARCHIVES[0]: {"bin/rustc": "#!/bin/bash\necho 'rustc 1.96.0 (ac68faa20 2026-05-25)'\n"},
    ARCHIVES[1]: {"bin/cargo": "#!/bin/bash\nprintf '%s\\n' \"$*\" >> \"$FAKE_LOGS/cargo.log\"\n"},
    ARCHIVES[2]: {"lib/rustlib/aarch64-apple-darwin/lib/libstd.rlib": ""},
    ARCHIVES[3]: {"lib/rustlib/aarch64-apple-ios/lib/libstd.rlib": ""},
}


def write_archive(path, name, payload):
    members = {"install.sh": INSTALL}
    members.update({"payload/" + relative: text for relative, text in payload.items()})
    with tarfile.open(str(path), "w:xz") as archive:
        for relative, text in members.items():
            data = text.encode("utf-8")
            info = tarfile.TarInfo(name + "/" + relative)
            info.size = len(data)
            info.mode = 0o755
            archive.addfile(info, io.BytesIO(data))


class PostCloneTests(unittest.TestCase):
    def setUp(self):
        holder = tempfile.TemporaryDirectory()
        self.addCleanup(holder.cleanup)
        self.temp = Path(holder.name).resolve()
        self.repo = self.temp / "repo"
        self.home = self.temp / "home"
        self.logs = self.temp / "logs"
        self.dist = self.temp / "dist"
        tools = self.temp / "tools"
        for folder in (self.repo / "ci_scripts", self.repo / "Config", self.home, self.logs, self.dist, tools):
            folder.mkdir(parents=True)
        shutil.copy2(str(SCRIPT), str(self.repo / "ci_scripts" / "ci_post_clone.sh"))
        (tools / "curl").write_text(CURL, encoding="utf-8")
        (tools / "curl").chmod(0o755)
        pins = []
        for name in ARCHIVES:
            archive = self.dist / (name + ".tar.xz")
            write_archive(archive, name, PAYLOADS[name])
            pins.append(hashlib.sha256(archive.read_bytes()).hexdigest() + "  " + archive.name + "\n")
        (self.repo / "ci_scripts" / "rust-toolchain.sha256").write_text("".join(pins), encoding="utf-8")
        self.local_config = self.repo / "Config" / "Local.xcconfig"
        self.environment = {
            "PATH": str(tools) + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(self.home),
            "TMPDIR": str(self.temp),
            "FAKE_DIST": str(self.dist),
            "FAKE_LOGS": str(self.logs),
        }

    def run_script(self, variables):
        environment = dict(self.environment)
        environment.update({key: value for key, value in variables.items() if value is not None})
        return subprocess.run(
            [str(self.repo / "ci_scripts" / "ci_post_clone.sh")],
            cwd=str(self.repo / "ci_scripts"),
            env=environment,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            universal_newlines=True,
            timeout=120,
        )

    def log(self, name):
        path = self.logs / name
        return path.read_text(encoding="utf-8").splitlines() if path.exists() else []

    def assert_nothing_installed(self):
        self.assertEqual(self.log("install.log"), [])
        self.assertEqual(self.log("cargo.log"), [])
        self.assertFalse((self.home / ".cargo").exists())
        self.assertFalse(self.local_config.exists())

    def test_script_is_executable_and_pins_the_official_archive_names(self):
        self.assertTrue(os.access(str(SCRIPT), os.X_OK))
        self.assertEqual(SCRIPT.read_text(encoding="utf-8").splitlines()[0], "#!/bin/bash")
        entries = [line.split("  ") for line in PINS.read_text(encoding="utf-8").splitlines()]
        self.assertEqual([name for _, name in entries], [name + ".tar.xz" for name in ARCHIVES])
        for digest, _ in entries:
            self.assertRegex(digest, r"^[0-9a-f]{64}$")

    def test_other_schemes_leave_the_checkout_untouched(self):
        for variables in ({}, {"CI_XCODE_SCHEME": "CoreAISamples"}, dict(ARCHIVE_SCOPE, CI_XCODE_SCHEME="SpeechPhone")):
            with self.subTest(variables=variables):
                result = self.run_script(variables)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(list(self.logs.iterdir()), [])
                self.assertEqual(list(self.home.iterdir()), [])
                self.assertFalse(self.local_config.exists())

    def test_ios_archive_gets_the_verified_toolchain_and_signing(self):
        result = self.run_script(ARCHIVE_SCOPE)
        self.assertEqual(result.returncode, 0, result.stderr)
        cargo_home = self.home / ".cargo"
        manifest = self.repo / "Vendor" / "IrodoriInputKit" / "rust" / "Cargo.toml"
        self.assertEqual(self.log("curl.log"), [DIST + name + ".tar.xz" for name in ARCHIVES])
        self.assertEqual(self.log("install.log"), ["--prefix=%s --disable-ldconfig" % cargo_home] * len(ARCHIVES))
        self.assertEqual(self.log("cargo.log"), ["fetch --locked --manifest-path %s" % manifest])
        self.assertEqual(
            (cargo_home / "config.toml").read_text(encoding="utf-8"),
            '[build]\nrustc = "%s"\n' % (cargo_home / "bin" / "rustc"),
        )
        self.assertEqual(
            self.local_config.read_text(encoding="utf-8").splitlines(),
            [
                "DEVELOPMENT_TEAM = A1B2C3D4E5",
                "CODE_SIGN_STYLE = Automatic",
                "CODE_SIGN_IDENTITY = Apple Development",
                "CODE_SIGNING_ALLOWED[sdk=iphoneos*] = YES",
                "COREAI_IOS_BUILD_NUMBER = 7",
            ],
        )
        self.assertNotIn("A1B2C3D4E5", result.stdout + result.stderr)
        self.assertEqual(sorted(path.name for path in self.temp.iterdir()), ["dist", "home", "logs", "repo", "tools"])

    def test_tampered_download_is_never_installed(self):
        archive = self.dist / (ARCHIVES[2] + ".tar.xz")
        data = bytearray(archive.read_bytes())
        data[-1] ^= 1
        archive.write_bytes(bytes(data))
        result = self.run_script(ARCHIVE_SCOPE)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(archive.name + " does not match its pinned SHA-256.", result.stderr)
        self.assertEqual(self.log("curl.log"), [DIST + name + ".tar.xz" for name in ARCHIVES[:3]])
        self.assert_nothing_installed()

    def test_shipped_pins_reject_unofficial_archives(self):
        shutil.copy2(str(PINS), str(self.repo / "ci_scripts" / "rust-toolchain.sha256"))
        result = self.run_script(ARCHIVE_SCOPE)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(ARCHIVES[0] + ".tar.xz does not match its pinned SHA-256.", result.stderr)
        self.assert_nothing_installed()

    def test_invalid_cloud_context_stops_before_any_download(self):
        changes = (
            {"CI_BUILD_NUMBER": "1"},
            {"CI_BUILD_NUMBER": "02"},
            {"CI_BUILD_NUMBER": "7a"},
            {"CI_BUILD_NUMBER": None},
            {"CI_TEAM_ID": None},
            {"CI_TEAM_ID": "a1b2c3d4e5"},
            {"CI_BUNDLE_ID": "com.coreai-samples.DemoApp"},
        )
        for change in changes:
            with self.subTest(change=change):
                result = self.run_script(dict(ARCHIVE_SCOPE, **change))
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.log("curl.log"), [])
                self.assert_nothing_installed()

    def test_existing_local_signing_is_not_replaced(self):
        self.local_config.write_text("DEVELOPMENT_TEAM = KEEP\n", encoding="utf-8")
        result = self.run_script(ARCHIVE_SCOPE)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.local_config.read_text(encoding="utf-8"), "DEVELOPMENT_TEAM = KEEP\n")
        self.assertEqual(self.log("curl.log"), [])

    def reset_checkout(self):
        shutil.rmtree(str(self.home / ".cargo"), ignore_errors=True)
        for path in [self.local_config] + list(self.logs.iterdir()):
            if path.exists():
                path.unlink()

    def assert_prepared_for_cloud_signing(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        cargo_home = self.home / ".cargo"
        manifest = self.repo / "Vendor" / "IrodoriInputKit" / "rust" / "Cargo.toml"
        self.assertEqual(self.log("curl.log"), [DIST + name + ".tar.xz" for name in ARCHIVES])
        self.assertEqual(self.log("install.log"), ["--prefix=%s --disable-ldconfig" % cargo_home] * len(ARCHIVES))
        self.assertEqual(self.log("cargo.log"), ["fetch --locked --manifest-path %s" % manifest])
        self.assertEqual(self.local_config.read_text(encoding="utf-8").splitlines(), CLOUD_SIGNING)
        self.assertEqual(result.stdout.splitlines().count(CLOUD_TEAM_NOTE), 1)
        self.assertNotIn("DEVELOPMENT_TEAM", result.stdout + result.stderr)

    def test_xcode_cloud_leaves_a_missing_team_to_automatic_signing(self):
        for flag in ("TRUE", "true", "True", "1"):
            for team in (None, ""):
                with self.subTest(flag=flag, team=team):
                    self.reset_checkout()
                    result = self.run_script(dict(CLOUD_SCOPE, CI_XCODE_CLOUD=flag, CI_TEAM_ID=team))
                    self.assert_prepared_for_cloud_signing(result)

    def test_xcode_cloud_never_writes_or_logs_an_unusable_team(self):
        for team in UNUSABLE_TEAMS:
            with self.subTest(team=team):
                self.reset_checkout()
                result = self.run_script(dict(CLOUD_SCOPE, CI_TEAM_ID=team))
                self.assert_prepared_for_cloud_signing(result)
                self.assertNotIn(TEAM_MARKER, (result.stdout + result.stderr).lower())
                self.assertNotIn(TEAM_MARKER, self.local_config.read_text(encoding="utf-8").lower())
                self.assertEqual(list(self.temp.rglob("*injected*")), [])

    def test_xcode_cloud_still_signs_with_a_valid_team(self):
        result = self.run_script(dict(CLOUD_SCOPE, CI_TEAM_ID="A1B2C3D4E5"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.local_config.read_text(encoding="utf-8").splitlines(),
            ["DEVELOPMENT_TEAM = A1B2C3D4E5"] + CLOUD_SIGNING,
        )
        self.assertNotIn(CLOUD_TEAM_NOTE, result.stdout)
        self.assertNotIn("A1B2C3D4E5", result.stdout + result.stderr)

    def test_unusable_team_outside_xcode_cloud_fails_before_any_download(self):
        for flag in (None, "", "FALSE", "0", "yes", "TRUE ", " 1", "TRUE\n"):
            for team in (None, UNUSABLE_TEAMS[5]):
                with self.subTest(flag=flag, team=team):
                    result = self.run_script(dict(ARCHIVE_SCOPE, CI_XCODE_CLOUD=flag, CI_TEAM_ID=team))
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("error: CI_TEAM_ID is not a 10-character team ID.", result.stderr)
                    self.assertNotIn(CLOUD_TEAM_NOTE, result.stdout)
                    self.assertNotIn(TEAM_MARKER, (result.stdout + result.stderr).lower())
                    self.assertEqual(self.log("curl.log"), [])
                    self.assert_nothing_installed()

    def test_xcode_cloud_team_fallback_keeps_every_other_check(self):
        for scheme in (None, "CoreAISamples", "SpeechPhone"):
            with self.subTest(scheme=scheme):
                result = self.run_script(dict(CLOUD_SCOPE, CI_XCODE_SCHEME=scheme))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn(CLOUD_TEAM_NOTE, result.stdout)
                self.assertEqual(list(self.logs.iterdir()), [])
                self.assertEqual(list(self.home.iterdir()), [])
                self.assertFalse(self.local_config.exists())
        changes = (
            {"CI_BUILD_NUMBER": None},
            {"CI_BUILD_NUMBER": "1"},
            {"CI_BUILD_NUMBER": "02"},
            {"CI_BUNDLE_ID": None},
            {"CI_BUNDLE_ID": "com.coreai-samples.DemoApp"},
        )
        for change in changes:
            with self.subTest(change=change):
                result = self.run_script(dict(CLOUD_SCOPE, **change))
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn(CLOUD_TEAM_NOTE, result.stdout)
                self.assertEqual(self.log("curl.log"), [])
                self.assert_nothing_installed()
        self.local_config.write_text("CODE_SIGN_STYLE = Manual\n", encoding="utf-8")
        result = self.run_script(CLOUD_SCOPE)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(CLOUD_TEAM_NOTE, result.stdout)
        self.assertEqual(self.local_config.read_text(encoding="utf-8"), "CODE_SIGN_STYLE = Manual\n")
        self.assertEqual(self.log("curl.log"), [])


if __name__ == "__main__":
    unittest.main()
