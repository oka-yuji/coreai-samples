import argparse
import hashlib
import importlib.util
import io
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent


def load(name):
    spec = importlib.util.spec_from_file_location("owner_publish_under_test", HERE / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


publish = load("publish")
contract = publish.contract
TEAM = "TEAM000001"
REPOSITORY = "oka-yuji/fixture-releases"
REPOSITORY_ID = 900000001
SERVICE = {
    "Label": contract.SERVICE, "BundleProgram": contract.EXECUTABLE,
    "ProgramArguments": ["CoreAISamples", "--local-tools-service"], "MachServices": {contract.SERVICE: True},
}
PINS = {"pins": [{"identity": "swift-markdown", "state": {"revision": "a" * 40, "version": "0.9.0"}}], "version": 3}
MERGED = {"merged_at": "2026-01-01T00:00:00Z", "base": {"ref": "main", "repo": {"id": 1}}, "head": {"repo": {"id": 1}}}
GIT = dict(
    os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="Owner",
    GIT_AUTHOR_EMAIL="owner@example.invalid", GIT_COMMITTER_NAME="Owner", GIT_COMMITTER_EMAIL="owner@example.invalid",
    GIT_AUTHOR_DATE="2026-01-01T00:00:00Z", GIT_COMMITTER_DATE="2026-01-01T00:00:00Z")
WRITES = (("release", "delete"), ("release", "edit"), ("release", "upload"))


def completed(argv, code=0, out="", err=""):
    return subprocess.CompletedProcess(argv, code, out, err)


class Bench:
    def __init__(self, root):
        self.root = root
        self.home = root / "home"
        self.origin = root / "origin"
        self.origin.mkdir()
        self.git("init", "--quiet", "-b", "main")
        self.baseline = self.commit({
            "CoreAISamples/App.swift": b"let version = 1\n", "docs/guide.md": b"guide\n",
            publish.PROJECT_SERVICE: plistlib.dumps(SERVICE), "CoreAISamplesKit/Package.resolved": json.dumps(PINS).encode(),
            "CoreAISamplesKit/Tests/KitTests.swift": b"test\n",
        })
        self.gh = root / "bin" / "gh"
        self.gh.parent.mkdir()
        self.gh.write_text("")
        self.gh.chmod(0o755)
        self.calls = []
        self.releases = [{"tag_name": "bootstrap-319", "draft": False, "prerelease": False, "assets": []}]
        self.assets = {}
        self.pulls = {}
        self.images = {}
        self.chosen = PINS
        self.dirty = False
        self.notary = "Accepted"
        self.during_build = None
        self.out = io.StringIO()
        self.destination = {"id": REPOSITORY_ID, "full_name": REPOSITORY, "private": True, "archived": False, "owner": {"id": 7}}

    def git(self, *arguments):
        result = subprocess.run(["/usr/bin/git", "-C", str(self.origin)] + list(arguments), env=GIT, check=True, stdout=subprocess.PIPE, encoding="utf-8")
        return result.stdout.strip()

    def commit(self, files, message="change"):
        for name, data in files.items():
            (self.origin / name).parent.mkdir(parents=True, exist_ok=True)
            (self.origin / name).write_bytes(data)
        self.git("add", "-A")
        self.git("commit", "--quiet", "-m", message)
        return self.git("rev-parse", "HEAD")

    def configure(self, **changes):
        config = {
            "schema": 1, "team_id": TEAM, "release_repository": REPOSITORY, "release_repository_id": REPOSITORY_ID,
            "notary_profile": "fixture-profile", "gh": str(self.gh), "path": os.environ.get("PATH", os.defpath),
            "baseline_source": self.baseline,
        }
        config.update(changes)
        contract.write_json(self.home / contract.SUPPORT / "publisher/config.json", config)

    def publisher(self):
        return publish.Publisher(home=self.home, runner=self.run, out=self.out, now=lambda: 1000, source_url=str(self.origin))

    def publish_once(self, dry_run=False, retry=False):
        return self.publisher().command_run(argparse.Namespace(dry_run=dry_run, retry=retry))

    def state(self):
        return json.loads((self.home / contract.SUPPORT / "publisher/state.json").read_text())

    def created(self):
        return [call for call in self.calls if call[1:3] == ["release", "create"]]

    def signed(self, argv):
        requirement = next(item[3:] for item in argv if item.startswith("-R="))
        path = Path(argv[-1])
        team = (path / "Contents/_CodeSignature/team").read_text() if path.is_dir() else path.read_bytes().decode().split()[1]
        return requirement.endswith('leaf[subject.OU] = "%s"' % team)

    def run(self, argv, timeout=900, env=None, cwd=None):
        self.calls.append(list(argv))
        tool = argv[0]
        if tool == "/usr/bin/git" and self.dirty and "status" in argv:
            return completed(argv, 0, "?? Config/Local.xcconfig\n")
        if tool == "/usr/bin/git":
            return contract.run(argv, timeout=timeout, env=env, cwd=cwd)
        if tool == str(self.gh):
            return self.github(argv)
        if tool == "/usr/bin/security":
            return completed(argv, 0, '  1) %s "Developer ID Application: Fixture Owner (%s)"\n     1 valid identities found\n' % ("A" * 40, TEAM))
        if tool == "/usr/bin/xcodebuild":
            return self.xcodebuild(argv, Path(cwd))
        if tool == "/usr/bin/codesign" and argv[1] == "--verify":
            return completed(argv) if self.signed(argv) else completed(argv, 3, "", "code failed to satisfy requirement")
        if tool == "/usr/bin/codesign" and argv[1] == "--sign":
            image = Path(argv[-1])
            folder = self.images.pop(hashlib.sha256(image.read_bytes()).hexdigest())
            image.write_bytes(image.read_bytes().replace(b"unsigned", TEAM.encode()))
            self.images[hashlib.sha256(image.read_bytes()).hexdigest()] = folder
            return completed(argv)
        if tool == "/usr/bin/xcrun" and argv[1] == "notarytool":
            return completed(argv, 0, json.dumps({"id": "fixture-submission", "status": self.notary}))
        if tool in ("/usr/bin/xcrun", "/usr/sbin/spctl"):
            return completed(argv)
        if tool == "/usr/bin/ditto" and argv[1] == "-c":
            Path(argv[-1]).write_bytes(b"zip")
            return completed(argv)
        if tool == "/usr/bin/ditto":
            shutil.copytree(argv[1], argv[2], symlinks=True)
            return completed(argv)
        if tool == "/usr/bin/hdiutil":
            return self.hdiutil(argv)
        raise AssertionError("unexpected command: %s" % argv)

    def hdiutil(self, argv):
        if argv[1] == "create":
            folder = self.root / ("image-%d" % len(self.images))
            shutil.copytree(argv[argv.index("-srcfolder") + 1], folder)
            image = ("fixture-image unsigned %d" % len(self.images)).encode()
            Path(argv[-1]).write_bytes(image)
            self.images[hashlib.sha256(image).hexdigest()] = folder
        elif argv[1] == "attach":
            mount = Path(argv[argv.index("-mountpoint") + 1])
            shutil.copytree(self.images[hashlib.sha256(Path(argv[-1]).read_bytes()).hexdigest()], mount, dirs_exist_ok=True)
        else:
            shutil.rmtree(argv[-1])
        return completed(argv)

    def xcodebuild(self, argv, source):
        if self.during_build:
            self.during_build()
        settings = dict(item.split("=", 1) for item in argv if re.fullmatch(r"[A-Z_]+=.*", item))
        app = Path(argv[argv.index("-archivePath") + 1]) / "Products/Applications" / contract.APP
        contents = app / "Contents"
        for folder in ("MacOS", "_CodeSignature", "Library/LaunchAgents"):
            (contents / folder).mkdir(parents=True)
        (contents / "MacOS/CoreAISamples").write_bytes(b"app")
        (contents / "_CodeSignature/team").write_text(settings["DEVELOPMENT_TEAM"])
        info = {"CFBundleIdentifier": contract.BUNDLE_ID, "CFBundleVersion": settings["CURRENT_PROJECT_VERSION"], "CFBundleExecutable": "CoreAISamples"}
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        shutil.copyfile(source / publish.PROJECT_SERVICE, app / contract.SERVICE_PLIST)
        state = {"object": {"dependencies": [
            {"packageRef": {"identity": pin["identity"], "kind": "remoteSourceControl"}, "state": {"checkoutState": pin["state"]}}
            for pin in self.chosen["pins"]
        ] + [{"packageRef": {"identity": "coreaisampleskit", "kind": "fileSystem"}, "state": {}}]}}
        workspace = Path(argv[argv.index("-derivedDataPath") + 1]) / "SourcePackages/workspace-state.json"
        workspace.parent.mkdir(parents=True)
        workspace.write_text(json.dumps(state))
        return completed(argv)

    def github(self, argv):
        path = argv[-1]
        if argv[1] == "api" and path == "repos/" + contract.SOURCE:
            return completed(argv, 0, json.dumps({"id": 1, "full_name": contract.SOURCE, "owner": {"id": 7}}))
        if argv[1] == "api" and path == "repositories/%d" % REPOSITORY_ID:
            return completed(argv, 0, json.dumps(self.destination))
        if argv[1] == "api" and path == "repos/%s/branches/main" % contract.SOURCE:
            return completed(argv, 0, json.dumps({"commit": {"sha": self.git("rev-parse", "main")}}))
        if argv[1] == "api" and path == "repos/%s/releases?per_page=100" % REPOSITORY:
            return completed(argv, 0, json.dumps(self.releases[:1]) + json.dumps(self.releases[1:]))
        if argv[1] == "api" and path.startswith("repos/%s/commits/" % contract.SOURCE):
            commit = path.split("/")[4]
            return completed(argv, 0, json.dumps(self.pulls.get(commit, [dict(MERGED, merge_commit_sha=commit)])))
        if argv[1] == "api" and path.startswith("repos/%s/releases/tags/" % REPOSITORY):
            return completed(argv, 0, json.dumps(next(item for item in self.releases if item["tag_name"] == path.rsplit("/", 1)[1])))
        if argv[1:3] == ["release", "download"]:
            directory = Path(argv[argv.index("--dir") + 1])
            (directory / contract.MANIFEST).write_bytes(self.assets[argv[3]][contract.MANIFEST])
            return completed(argv)
        if argv[1:3] == ["release", "create"]:
            files = [Path(item) for item in argv[4:argv.index("--repo")]]
            self.assets[argv[3]] = {item.name: item.read_bytes() for item in files}
            assets = [{"name": item.name, "size": item.stat().st_size} for item in files]
            self.releases.append({"tag_name": argv[3], "draft": False, "prerelease": False, "assets": assets})
            return completed(argv)
        raise AssertionError("unexpected gh call: %s" % argv)


class PublisherTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="owner publish ")
        self.addCleanup(directory.cleanup)
        self.bench = Bench(Path(directory.name))

    def assert_no_rewrites(self):
        for call in self.bench.calls:
            self.assertNotIn(tuple(call[1:3]), WRITES)
            self.assertNotIn("--target", call)
            self.assertNotIn("--clobber", call)
        self.assertNotIn("fixture-releases", self.bench.out.getvalue())
        self.assertNotIn(TEAM, self.bench.out.getvalue())

    def test_without_configuration_nothing_is_published(self):
        bench = self.bench
        self.assertEqual(bench.publish_once(), 0)
        self.assertEqual(bench.calls, [])
        self.assertIn("not configured", bench.out.getvalue())

    def test_documentation_and_test_changes_do_not_release(self):
        bench = self.bench
        bench.configure()
        bench.commit({"docs/guide.md": b"new guide\n", "README.md": b"readme\n"})
        bench.commit({"CoreAISamplesKit/Tests/KitTests.swift": b"more tests\n"})
        self.assertEqual(bench.publish_once(), 0)
        self.assertIn("no app input changes since source %s" % bench.baseline[:12], bench.state()["result"])
        self.assertFalse(any(call[0] == "/usr/bin/xcodebuild" for call in bench.calls))
        self.assertEqual(bench.created(), [])
        self.assert_no_rewrites()

    def test_app_input_change_publishes_a_verified_release_once(self):
        bench = self.bench
        bench.configure()
        bench.commit({"docs/guide.md": b"new guide\n"})
        head = bench.commit({"CoreAISamples/App.swift": b"let version = 2\n"})
        self.assertEqual(bench.publish_once(dry_run=True), 0)
        self.assertIn("dry run: mac-3 would be built from %s" % head[:12], bench.state()["result"])
        self.assertEqual(bench.created(), [])
        self.assertEqual(bench.publish_once(), 0)
        created = bench.created()
        self.assertEqual(len(created), 1)
        self.assertEqual(created[0][3:4] + [Path(item).name for item in created[0][4:6]], ["mac-3", contract.DMG, contract.MANIFEST])
        manifest = json.loads(bench.assets["mac-3"][contract.MANIFEST])
        self.assertEqual(contract.check_manifest(manifest, 3, TEAM, True)["source_sha"], head)
        self.assertEqual(manifest["dmg_sha256"], hashlib.sha256(bench.assets["mac-3"][contract.DMG]).hexdigest())
        build = next(call for call in bench.calls if call[0] == "/usr/bin/xcodebuild")
        self.assertIn("CURRENT_PROJECT_VERSION=3", build)
        self.assertIn("-onlyUsePackageVersionsFromResolvedFile", build)
        attach = max(index for index, call in enumerate(bench.calls) if call[:2] == ["/usr/bin/hdiutil", "attach"])
        fetches = [index for index, call in enumerate(bench.calls) if "fetch" in call]
        self.assertGreater(max(fetches), attach)
        self.assertEqual(bench.state()["published"], {"version": 3, "source": head})
        self.assertEqual(bench.publish_once(), 0)
        bench.commit({"docs/guide.md": b"third guide\n"})
        self.assertEqual(bench.publish_once(), 0)
        self.assertIn("no app input changes since source %s" % head[:12], bench.state()["result"])
        self.assertEqual(len(bench.created()), 1)
        self.assertFalse((bench.home / contract.CACHES / "work.noindex").exists() and any((bench.home / contract.CACHES / "work.noindex").iterdir()))
        self.assert_no_rewrites()

    def test_unapproved_destinations_never_release(self):
        bench = self.bench
        bench.configure()
        bench.commit({"CoreAISamples/App.swift": b"let version = 2\n"})
        changes = [{"private": False}, {"owner": {"id": 8}}, {"id": 900000002}, {"full_name": "oka-yuji/other-releases"}, {"archived": True}]
        for change in changes:
            with self.subTest(change=change):
                bench.calls.clear()
                bench.destination = dict(bench.destination, **change)
                self.assertEqual(bench.publish_once(), 1)
                self.assertIn("not the approved private repository", bench.state()["result"])
                self.assertFalse(any(call[0] == "/usr/bin/git" for call in bench.calls))
                bench.destination = {"id": REPOSITORY_ID, "full_name": REPOSITORY, "private": True, "archived": False, "owner": {"id": 7}}
        for repository in ("someone-else/releases", contract.SOURCE):
            with self.subTest(repository=repository):
                bench.configure(release_repository=repository)
                self.assertEqual(bench.publish_once(), 1)
                self.assertIn("another repository of the source owner", bench.out.getvalue())
        self.assertEqual(bench.created(), [])
        self.assert_no_rewrites()

    def test_only_exact_merged_pull_requests_of_the_source_repository_publish(self):
        bench = self.bench
        bench.configure()
        pushed = bench.commit({"CoreAISamples/App.swift": b"let version = 2\n"})
        head = bench.commit({"docs/guide.md": b"new guide\n"})
        exact = dict(MERGED, merge_commit_sha=head)
        bench.pulls[pushed] = [dict(MERGED, merge_commit_sha=pushed, head={"repo": {"id": 2}})]
        contract.write_json(bench.home / contract.SUPPORT / "publisher/state.json", {"schema": 1, "approved": [pushed, head]})
        variants = [
            dict(exact, head={"repo": {"id": 2}}), dict(exact, head={"repo": None}),
            dict(exact, base={"ref": "main", "repo": {"id": 2}}), dict(exact, base={"ref": "release", "repo": {"id": 1}}),
            dict(exact, merge_commit_sha=pushed), dict(exact, merge_commit_sha=None), dict(exact, merged_at=None),
        ]
        for pull in variants:
            with self.subTest(pull=pull):
                bench.pulls[head] = [pull]
                self.assertEqual(bench.publish_once(), 1)
                self.assertIn("commit %s did not come from a merged pull request" % head[:12], bench.state()["result"])
        bench.pulls[head] = [dict(exact, head={"repo": {"id": 2}}), exact]
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("commit %s did not come from a merged pull request" % pushed[:12], bench.state()["result"])
        bench.pulls[pushed] = [dict(MERGED, merge_commit_sha=head)]
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("commit %s did not come from a merged pull request" % pushed[:12], bench.state()["result"])
        self.assertFalse(any(call[0] == "/usr/bin/xcodebuild" for call in bench.calls))
        with self.assertRaises(SystemExit), mock.patch("sys.stderr", io.StringIO()):
            publish.parser().parse_args(["approve", "--commit", pushed])
        self.assertFalse(hasattr(bench.publisher(), "command_approve"))
        bench.pulls[pushed] = [dict(MERGED, merge_commit_sha=pushed)]
        self.assertEqual(bench.publish_once(), 0)
        self.assertEqual([call[3] for call in bench.created()], ["mac-3"])
        self.assert_no_rewrites()

    def test_main_moving_or_the_destination_changing_during_the_build_is_not_published(self):
        bench = self.bench
        bench.configure()
        bench.commit({"CoreAISamples/App.swift": b"let version = 2\n"})
        bench.during_build = lambda: bench.commit({"docs/guide.md": b"newer guide\n"})
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("main changed during the build", bench.state()["result"])
        self.assertEqual(bench.created(), [])
        head = bench.git("rev-parse", "main")
        bench.during_build = lambda: bench.destination.update(private=False)
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("not the approved private repository", bench.state()["result"])
        self.assertEqual((bench.created(), bench.state()["failed"]), ([], head))
        bench.destination["private"] = True
        bench.during_build = None
        self.assertEqual(bench.publish_once(retry=True), 0)
        self.assertEqual([call[3] for call in bench.created()], ["mac-3"])
        self.assertEqual(bench.state()["published"], {"version": 3, "source": head})
        self.assert_no_rewrites()

    def test_history_rewritten_during_the_build_is_not_published(self):
        bench = self.bench
        bench.configure()
        bench.commit({"CoreAISamples/App.swift": b"let version = 2\n"})

        def rewrite():
            bench.git("reset", "--quiet", "--hard", bench.baseline)
            bench.commit({"CoreAISamples/App.swift": b"let version = 3\n"}, "replacement")

        bench.during_build = rewrite
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("main changed during the build", bench.state()["result"])
        self.assertEqual(bench.created(), [])
        self.assert_no_rewrites()

    def test_side_branch_baseline_or_concurrent_release_is_refused(self):
        bench = self.bench
        bench.git("checkout", "--quiet", "-b", "side")
        side = bench.commit({"CoreAISamples/Side.swift": b"side\n"})
        bench.git("checkout", "--quiet", "main")
        bench.commit({"docs/guide.md": b"main\n"})
        bench.git("merge", "--quiet", "--no-ff", "-m", "merge", "side")
        bench.configure(baseline_source=side)
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("is not on the first-parent history of main", bench.state()["result"])
        bench.configure()
        bench.during_build = lambda: bench.releases.append({"tag_name": "mac-4", "draft": False, "prerelease": False, "assets": []})
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("version 3 or later appeared during the build", bench.state()["result"])
        self.assertEqual(bench.created(), [])
        self.assert_no_rewrites()

    def test_existing_draft_or_later_release_is_never_rewritten(self):
        bench = self.bench
        bench.configure()
        bench.commit({"CoreAISamples/App.swift": b"let version = 2\n"})
        bench.releases.append({"tag_name": "mac-2", "draft": True, "prerelease": False, "assets": []})
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("mac-2 is not a published release", bench.state()["result"])
        bench.releases[-1]["draft"] = False
        bench.releases.append({"tag_name": "mac-5", "draft": False, "prerelease": True, "assets": []})
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("mac-5 is not a published release", bench.state()["result"])
        self.assertEqual(bench.created(), [])
        self.assert_no_rewrites()

    def test_unclean_checkout_or_mismatched_package_pins_stop_the_release(self):
        bench = self.bench
        bench.configure()
        bench.commit({"CoreAISamplesKit/Sources/Kit/Kit.swift": b"let kit = 2\n"})
        bench.dirty = True
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("the clean checkout does not match the source commit", bench.state()["result"])
        self.assertFalse(any(call[0] == "/usr/bin/xcodebuild" for call in bench.calls))
        bench.dirty = False
        bench.chosen = {"pins": [{"identity": "swift-markdown", "state": {"revision": "b" * 40, "version": "0.9.1"}}]}
        self.assertEqual(bench.publish_once(retry=True), 1)
        self.assertIn("differ from CoreAISamplesKit/Package.resolved", bench.state()["result"])
        self.assertEqual(bench.created(), [])
        self.assert_no_rewrites()

    def test_a_failed_attempt_is_repeated_only_on_request_or_after_main_moves(self):
        bench = self.bench
        bench.configure()
        bench.commit({"CoreAISamples/App.swift": b"let version = 2\n"})

        def builds():
            return sum(call[0] == "/usr/bin/xcodebuild" for call in bench.calls)

        bench.notary = "Invalid"
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("app notarization was not accepted (submission fixture-submission)", bench.state()["result"])
        self.assertEqual(bench.publish_once(), 1)
        self.assertIn("mac-2 from %s failed before" % bench.git("rev-parse", "main")[:12], bench.state()["result"])
        self.assertEqual(builds(), 1)
        self.assertEqual(bench.publish_once(retry=True), 1)
        self.assertEqual(builds(), 2)
        bench.notary = "Accepted"
        head = bench.commit({"docs/guide.md": b"new guide\n"})
        self.assertEqual(bench.publish_once(), 0)
        self.assertEqual((builds(), [call[3] for call in bench.created()]), (3, ["mac-3"]))
        self.assertEqual((bench.state()["published"]["source"], bench.state()["failed"]), (head, None))
        self.assert_no_rewrites()

    def test_setup_installs_the_publisher_agent(self):
        bench = self.bench
        arguments = argparse.Namespace(
            release_repo=REPOSITORY, release_repo_id=REPOSITORY_ID, team_id=TEAM, notary_profile="fixture-profile",
            baseline=bench.baseline, gh=str(bench.gh), interval=1800, no_load=True)
        with mock.patch("builtins.print") as printed:
            self.assertEqual(bench.publisher().command_status(None), 0)
        self.assertIn("publisher: not configured", printed.call_args[0][0])
        self.assertFalse(bench.home.exists())
        with mock.patch("builtins.print") as printed:
            self.assertEqual(bench.publisher().command_setup(arguments), 0)
        agent = plistlib.loads((bench.home / "Library/LaunchAgents" / (publish.LABEL + ".plist")).read_bytes())
        binary = bench.home / contract.SUPPORT / "publisher/bin"
        self.assertEqual(agent["ProgramArguments"], ["/usr/bin/python3", "-I", "-B", str(binary / "publish.py"), "run"])
        self.assertEqual((agent["StartInterval"], agent["ProcessType"]), (1800, "Background"))
        config = json.loads((bench.home / contract.SUPPORT / "publisher/config.json").read_text())
        self.assertEqual(config["baseline_source"], bench.baseline)
        self.assertEqual(stat.S_IMODE(os.stat(bench.home / contract.SUPPORT / "publisher/config.json").st_mode), 0o600)
        self.assertFalse(any(call[0] == "/bin/launchctl" for call in bench.calls))
        self.assertNotIn("fixture-releases", str(printed.call_args_list))
        self.assertNotIn("Fixture Owner", str(printed.call_args_list))


if __name__ == "__main__":
    unittest.main()
