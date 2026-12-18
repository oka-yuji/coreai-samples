import argparse
import importlib.util
import json
import os
import re
import shutil
import sys
import tempfile
import time
from pathlib import Path


def load_contract():
    name = "owner_distribution_contract"
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, Path(__file__).resolve().with_name("contract.py"))
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        spec.loader.exec_module(module)
    return sys.modules[name]


contract = load_contract()
Refusal = contract.Refusal
LABEL = "com.coreai-samples.OwnerDistribution.Publisher"
APP_INPUTS = (
    "CoreAISamples/", "CoreAISamples.xcodeproj/", "CoreAISamplesKit/", "Vendor/", "Config/Mac/",
    "Config/Signing.xcconfig", "Tools/Irodori/build-inputs.sh", "project.yml",
)
NOT_APP_INPUTS = ("CoreAISamplesKit/Tests/",)
PROJECT_SERVICE = "Config/Mac/" + contract.SERVICE + ".plist"
PROFILE = re.compile(r"[A-Za-z0-9._-]{1,64}")


def is_app_input(path):
    if path.startswith(NOT_APP_INPUTS):
        return False
    return any(path == entry or (entry.endswith("/") and path.startswith(entry)) for entry in APP_INPUTS)


class Decision:
    def __init__(self, reason, source=None, version=None, previous=None, commits=()):
        self.reason = reason
        self.source = source
        self.version = version
        self.previous = previous
        self.commits = list(commits)


class Publisher:
    def __init__(self, home=None, runner=contract.run, out=None, now=time.time, source_url=contract.SOURCE_URL):
        self.home = Path(home) if home else Path.home()
        self.root = self.home / contract.SUPPORT / "publisher"
        self.mirror = self.home / contract.CACHES / "mirror.git"
        self.work = self.home / contract.CACHES / "work.noindex"
        self.runner = runner
        self.out = out or sys.stdout
        self.now = now
        self.source_url = source_url
        self.secrets = []
        self.tools = contract.Tools(runner, self.secrets)
        self.config = None
        self.github = None

    def say(self, message):
        contract.log(self.out, "publisher", message, self.secrets)

    def configure(self, config=None):
        config = contract.load_json(self.root / "config.json") if config is None else config
        if config is None:
            return None
        contract.check_config(config)
        if not (isinstance(config.get("notary_profile"), str) and PROFILE.fullmatch(config["notary_profile"])):
            raise Refusal("the notary profile name is invalid")
        baseline = config.get("baseline_source")
        if baseline is not None and not (isinstance(baseline, str) and contract.SHA.fullmatch(baseline)):
            raise Refusal("the baseline must be a full lowercase commit SHA")
        self.secrets[:] = contract.private_values(config) + [config["notary_profile"]]
        self.tools.env = dict(
            os.environ, GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1", NO_COLOR="1", GIT_TERMINAL_PROMPT="0",
            GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        if isinstance(config.get("path"), str) and config["path"]:
            self.tools.env["PATH"] = config["path"]
        self.github = contract.GitHub(self.tools, config["gh"])
        self.config = config
        return config

    def state(self):
        state = contract.load_json(self.root / "state.json") or {"schema": 1}
        if not isinstance(state, dict) or state.get("schema") != 1:
            raise Refusal("the publisher state has an unknown format")
        return state

    def record(self, message, **fields):
        state = self.state()
        changed = state.get("result") != message
        state.update(fields, checked=int(self.now()), result=message)
        contract.write_json(self.root / "state.json", state)
        if changed or self.out.isatty():
            self.say(message)

    def git(self, *arguments, cwd=None):
        words = list(arguments)
        while words and words[0] in ("--git-dir", "-C"):
            words = words[2:]
        step = "git " + str(words[0] if words else "")
        return self.tools.call(["/usr/bin/git"] + list(arguments), step, timeout=1800, cwd=cwd).strip()

    def repo(self, *arguments):
        return self.git("--git-dir", self.mirror, *arguments)

    def fetch(self):
        if not (self.mirror / "HEAD").is_file():
            self.git("init", "--bare", "--quiet", self.mirror)
        self.repo("fetch", "--quiet", "--no-tags", self.source_url, "+refs/heads/%s:refs/heads/%s" % (contract.BRANCH, contract.BRANCH))
        return self.repo("rev-parse", "--verify", "refs/heads/%s^{commit}" % contract.BRANCH)

    def count(self, commit):
        return int(self.repo("rev-list", "--first-parent", "--count", commit))

    def changed(self, older, newer):
        output = self.tools.call(
            ["/usr/bin/git", "--git-dir", self.mirror, "diff", "--name-only", "-z", "--no-renames", older, newer], "git diff")
        return [name for name in output.split("\0") if name]

    def lineage(self, previous, head):
        try:
            self.repo("rev-parse", "--verify", "--quiet", previous + "^{commit}")
            self.repo("merge-base", "--is-ancestor", previous, head)
        except Refusal:
            raise Refusal("%s is not an ancestor of main" % previous[:12])
        commits = self.repo("rev-list", "--first-parent", "%s..%s" % (previous, head)).split()
        if self.count(head) != self.count(previous) + len(commits):
            raise Refusal("%s is not on the first-parent history of main" % previous[:12])
        return commits

    @staticmethod
    def merged_here(pull, source_id, commit):
        if not isinstance(pull, dict) or type(source_id) is not int:
            return False
        base = pull.get("base") or {}
        head = pull.get("head") or {}
        return (
            isinstance(pull.get("merged_at"), str)
            and bool(pull["merged_at"])
            and pull.get("merge_commit_sha") == commit
            and base.get("ref") == contract.BRANCH
            and (base.get("repo") or {}).get("id") == source_id
            and (head.get("repo") or {}).get("id") == source_id
        )

    def provenance(self, commits, source):
        for index, commit in enumerate(commits):
            if index > 0 and not any(is_app_input(path) for path in self.changed(commit + "^", commit)):
                continue
            pulls = self.github.api("repos/%s/commits/%s/pulls" % (contract.SOURCE, commit))
            if not (isinstance(pulls, list) and any(self.merged_here(pull, source.get("id"), commit) for pull in pulls)):
                raise Refusal("commit %s did not come from a merged pull request of the source repository" % commit[:12])

    def releases(self):
        return contract.managed(self.github.pages("repos/%s/releases?per_page=100" % self.config["release_repository"]))

    def released_source(self, version):
        with tempfile.TemporaryDirectory(dir=self.workspace()) as name:
            self.github.download("mac-%d" % version, self.config["release_repository"], [contract.MANIFEST], name)
            manifest = contract.load_json(Path(name) / contract.MANIFEST)
            return contract.check_manifest(manifest, version, self.config["team_id"], True)["source_sha"]

    def workspace(self):
        self.work.mkdir(mode=0o700, parents=True, exist_ok=True)
        return self.work

    def plan(self):
        source = contract.verify_destination(self.github, self.config)
        head = self.fetch()
        remote = self.github.api("repos/%s/branches/%s" % (contract.SOURCE, contract.BRANCH))
        if not isinstance(remote, dict) or (remote.get("commit") or {}).get("sha") != head:
            raise Refusal("main changed during the check; it is checked again on the next run")
        tags = self.releases()
        if tags:
            last, release = tags[-1]
            if release.get("draft") or release.get("prerelease"):
                raise Refusal("mac-%d is not a published release; inspect it manually" % last)
            previous = self.released_source(last)
        else:
            last, previous = None, self.config.get("baseline_source")
            if not previous:
                raise Refusal("the first managed release needs the baseline source commit from setup")
        commits = self.lineage(previous, head)
        if last is not None and self.count(previous) != last:
            raise Refusal("mac-%d does not match the first-parent count of its source" % last)
        if not commits:
            return Decision("main has no commits after source %s" % previous[:12])
        if not any(is_app_input(path) for path in self.changed(previous, head)):
            return Decision("no app input changes since source %s" % previous[:12])
        self.provenance(commits, source)
        version = self.count(head)
        if any(number >= version for number, _ in tags):
            raise Refusal("a release with version %d or later already exists" % version)
        return Decision("ready", head, version, previous, commits)

    def identity(self):
        output = self.tools.call(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], "signing identity lookup", timeout=60)
        pattern = r'^\s*\d+\)\s+([0-9A-F]{40})\s+"(Developer ID Application: (.*) \(%s\))"\s*$' % self.config["team_id"]
        found = re.findall(pattern, output, re.M)
        if len(found) != 1:
            raise Refusal("expected exactly one Developer ID Application identity for the team")
        self.secrets.extend(found[0][1:])
        return found[0][0]

    def checkout(self, decision, workdir):
        source = workdir / "source"
        self.git("clone", "--quiet", "--no-hardlinks", "--no-checkout", "--single-branch", "--branch", contract.BRANCH, self.mirror, source)
        self.git("-C", source, "checkout", "--quiet", "--detach", decision.source)
        if self.git("-C", source, "rev-parse", "HEAD") != decision.source or self.git("-C", source, "status", "--porcelain", "--ignored"):
            raise Refusal("the clean checkout does not match the source commit")
        return source

    def build(self, decision, source, workdir):
        derived = workdir / "DerivedData"
        archive = workdir / "CoreAITools.xcarchive"
        team = self.config["team_id"]
        self.tools.call([
            "/usr/bin/xcodebuild", "-project", "CoreAISamples.xcodeproj", "-scheme", "CoreAISamples",
            "-configuration", "Release", "-destination", "generic/platform=macOS", "-derivedDataPath", derived,
            "-onlyUsePackageVersionsFromResolvedFile", "-quiet", "archive", "-archivePath", archive,
            "CODE_SIGN_STYLE=Manual", "CODE_SIGN_IDENTITY=Developer ID Application", "DEVELOPMENT_TEAM=" + team,
            "OTHER_CODE_SIGN_FLAGS=--timestamp", "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO",
            "CURRENT_PROJECT_VERSION=%d" % decision.version,
        ], "Release archive build", timeout=4 * 3600, cwd=source)
        app = archive / "Products/Applications" / contract.APP
        if contract.bundle_version(app) != decision.version:
            raise Refusal("the built app has an unexpected version")
        if contract.service_definition(app) != contract.read_plist(source / PROJECT_SERVICE):
            raise Refusal("the built app does not carry the integration service definition of the source")
        self.check_pins(source, derived)
        self.tools.call(
            ["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=" + contract.requirement(team, contract.BUNDLE_ID), app],
            "built app signature check", timeout=1800)
        return app

    def check_pins(self, source, derived):
        def pins(items):
            return {identity: (state.get("version"), state.get("revision")) for identity, state in items}
        try:
            recorded = pins(
                (pin["identity"], pin["state"])
                for pin in contract.load_json(source / "CoreAISamplesKit/Package.resolved")["pins"])
            chosen = pins(
                (item["packageRef"]["identity"], item["state"].get("checkoutState", item["state"]))
                for item in contract.load_json(derived / "SourcePackages/workspace-state.json")["object"]["dependencies"]
                if item["packageRef"]["kind"] != "fileSystem")
        except (TypeError, KeyError, AttributeError):
            raise Refusal("the package pins could not be read")
        if recorded != chosen:
            raise Refusal("the packages selected by Xcode differ from CoreAISamplesKit/Package.resolved")

    def notarize(self, submission, stapled, step):
        output = self.tools.call([
            "/usr/bin/xcrun", "notarytool", "submit", submission, "--keychain-profile", self.config["notary_profile"],
            "--wait", "--timeout", "2h", "--output-format", "json",
        ], step, timeout=3 * 3600)
        try:
            result = json.loads(output)
        except ValueError:
            result = None
        if not isinstance(result, dict) or result.get("status") != "Accepted":
            submission_id = str(result.get("id", "unknown"))[:64] if isinstance(result, dict) else "unknown"
            raise Refusal("%s was not accepted (submission %s)" % (step, submission_id))
        self.tools.call(["/usr/bin/xcrun", "stapler", "staple", stapled], step + " stapling", timeout=600)
        self.tools.call(["/usr/bin/xcrun", "stapler", "validate", stapled], step + " ticket check", timeout=600)

    def package(self, decision, app, workdir, identity):
        team = self.config["team_id"]
        archive = workdir / "app.zip"
        self.tools.call(["/usr/bin/ditto", "-c", "-k", "--keepParent", app, archive], "app archive", timeout=1800)
        self.notarize(archive, app, "app notarization")
        self.tools.call(["/usr/sbin/spctl", "--assess", "--type", "execute", app], "app Gatekeeper check", timeout=1800)
        image = workdir / "image"
        image.mkdir()
        self.tools.call(["/usr/bin/ditto", app, image / contract.APP], "image staging", timeout=1800)
        inner = contract.inner_manifest(decision.version, decision.source, team)
        contract.write_json(image / contract.MANIFEST, inner, mode=0o644)
        dmg = workdir / contract.DMG
        self.tools.call([
            "/usr/bin/hdiutil", "create", "-volname", contract.VOLUME, "-srcfolder", image,
            "-format", "UDZO", "-fs", "HFS+", dmg,
        ], "disk image creation", timeout=3600)
        self.tools.call(["/usr/bin/codesign", "--sign", identity, "--timestamp", dmg], "disk image signing", timeout=600)
        self.notarize(dmg, dmg, "disk image notarization")
        manifest = dict(inner, dmg_sha256=contract.sha256(dmg), dmg_size=dmg.stat().st_size)
        contract.write_json(workdir / contract.MANIFEST, manifest, mode=0o644)
        contract.verify_image(self.tools, dmg, team, manifest)
        check = workdir / "check"
        check.mkdir()
        contract.extract(self.tools, dmg, manifest, team, check / contract.APP, check / "mount")
        return dmg, workdir / contract.MANIFEST

    def recheck(self, decision):
        source = contract.verify_destination(self.github, self.config)
        head = self.fetch()
        remote = self.github.api("repos/%s/branches/%s" % (contract.SOURCE, contract.BRANCH))
        if head != decision.source or not isinstance(remote, dict) or (remote.get("commit") or {}).get("sha") != head:
            raise Refusal("main changed during the build; nothing is published and the new head is checked on the next run")
        if self.lineage(decision.previous, decision.source) != decision.commits:
            raise Refusal("the history before the release changed during the build")
        self.provenance(decision.commits, source)
        if any(number >= decision.version for number, _ in self.releases()):
            raise Refusal("a release with version %d or later appeared during the build" % decision.version)

    def publish(self, decision, dmg, manifest):
        tag = "mac-%d" % decision.version
        repository = self.config["release_repository"]
        self.tools.call([
            self.config["gh"], "release", "create", tag, dmg, manifest, "--repo", repository,
            "--title", "Core AI Tools %d" % decision.version,
            "--notes", "Source %s@%s" % (contract.SOURCE, decision.source),
        ], "release creation", timeout=7200)
        release = self.github.api("repos/%s/releases/tags/%s" % (repository, tag))
        assets = release.get("assets", []) if isinstance(release, dict) else []
        sizes = {asset.get("name"): asset.get("size") for asset in assets if isinstance(asset, dict)}
        expected = {contract.DMG: dmg.stat().st_size, contract.MANIFEST: manifest.stat().st_size}
        if not isinstance(release, dict) or release.get("draft") is not False or sizes != expected:
            raise Refusal("%s is incomplete; inspect it manually" % tag)

    def release(self, dry_run, retry=False):
        decision = self.plan()
        if decision.version is None:
            self.record("no release: " + decision.reason)
            return 0
        if dry_run:
            self.record("dry run: mac-%d would be built from %s" % (decision.version, decision.source[:12]))
            return 0
        if self.state().get("failed") == decision.source and not retry:
            self.record("no release: mac-%d from %s failed before; after fixing the cause, run publish.py run --retry" % (
                decision.version, decision.source[:12]))
            return 1
        identity = self.identity()
        shutil.rmtree(self.work, ignore_errors=True)
        workdir = Path(tempfile.mkdtemp(prefix="mac-%d-" % decision.version, dir=self.workspace()))
        try:
            self.say("building mac-%d from %s" % (decision.version, decision.source[:12]))
            source = self.checkout(decision, workdir)
            app = self.build(decision, source, workdir)
            dmg, manifest = self.package(decision, app, workdir, identity)
            self.recheck(decision)
            self.publish(decision, dmg, manifest)
        except (Refusal, OSError):
            state = self.state()
            state["failed"] = decision.source
            contract.write_json(self.root / "state.json", state)
            raise
        finally:
            shutil.rmtree(workdir, ignore_errors=True)
        self.record(
            "published mac-%d from %s" % (decision.version, decision.source[:12]),
            published={"version": decision.version, "source": decision.source}, failed=None)
        return 0

    def command_run(self, arguments):
        try:
            if self.configure() is None:
                self.say("not configured; nothing is published")
                return 0
            with contract.locked(self.root / "lock"):
                return self.release(arguments.dry_run, arguments.retry)
        except contract.Busy as error:
            self.say("skipped: %s" % error)
            return 0
        except (Refusal, OSError) as error:
            message = "no release: " + contract.describe(error)
            try:
                self.record(message)
            except (Refusal, OSError):
                self.say(message)
            return 1

    def command_status(self, arguments):
        try:
            configured = self.configure() is not None
            state = self.state()
        except Refusal as error:
            print("publisher: unreadable (%s)" % error)
            return 1
        published = state.get("published") or {}
        checked = state.get("checked")
        lines = [
            "publisher: %s" % ("configured" if configured else "not configured"),
            "agent: %s" % ("installed" if (self.home / "Library/LaunchAgents" / (LABEL + ".plist")).is_file() else "not installed"),
            "last check: %s" % (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(checked)) if checked else "never"),
            "last result: %s" % (state.get("result") or "none"),
            "last published: %s" % ("mac-%d from %s" % (published["version"], published["source"][:12]) if published else "none"),
            "failed source: %s" % (state.get("failed") or "none")[:12],
        ]
        print(contract.redact("\n".join(lines), self.secrets))
        return 0

    def command_setup(self, arguments):
        gh = arguments.gh or shutil.which("gh") or ""
        config = {
            "schema": 1, "team_id": arguments.team_id, "release_repository": arguments.release_repo,
            "release_repository_id": arguments.release_repo_id, "notary_profile": arguments.notary_profile,
            "gh": os.path.abspath(gh) if gh else "", "path": os.environ.get("PATH", os.defpath),
        }
        if arguments.baseline:
            config["baseline_source"] = arguments.baseline
        try:
            if not 300 <= arguments.interval <= 86400:
                raise Refusal("the interval must be between 300 and 86400 seconds")
            self.configure(config)
            if not os.access(config["gh"], os.X_OK):
                raise Refusal("gh was not found; pass --gh")
            contract.verify_destination(self.github, config)
            self.identity()
            contract.write_json(self.root / "config.json", config)
            outcome = contract.install_agent(
                self.tools, self.home, LABEL, ["contract.py", "publish.py"], ["run"], arguments.interval, "Background",
                not arguments.no_load)
        except (Refusal, OSError) as error:
            print("Setup stopped: %s" % contract.redact(contract.describe(error), self.secrets))
            return 1
        print(contract.redact("Publisher configured. Agent %s." % outcome, self.secrets))
        return 0


def parser():
    result = argparse.ArgumentParser(prog="publish.py", description="Owner-only publisher of signed Mac builds of Core AI Tools.")
    commands = result.add_subparsers(dest="command", required=True)
    setup = commands.add_parser("setup", help="write the local configuration and install the publisher agent")
    setup.add_argument("--release-repo", required=True, metavar="OWNER/NAME", help="private release repository of the source owner")
    setup.add_argument("--release-repo-id", required=True, type=int, metavar="ID", help="numeric ID of that repository")
    setup.add_argument("--team-id", required=True, metavar="TEAM", help="Developer ID team ID")
    setup.add_argument("--notary-profile", required=True, metavar="NAME", help="notarytool keychain profile")
    setup.add_argument("--baseline", metavar="SHA", help="source commit of the installed build, used until the first managed release")
    setup.add_argument("--gh", metavar="PATH", help="gh executable (default: gh on PATH)")
    setup.add_argument("--interval", type=int, default=1800, metavar="SECONDS", help="agent interval (default 1800)")
    setup.add_argument("--no-load", action="store_true", help="write the agent without loading it")
    run = commands.add_parser("run", help="check main once and publish a release when app inputs changed")
    run.add_argument("--dry-run", action="store_true", help="stop after the decision")
    run.add_argument("--retry", action="store_true", help="build a source again after its earlier attempt failed")
    commands.add_parser("status", help="show the last decision")
    return result


def main(argv=None):
    arguments = parser().parse_args(argv)
    publisher = Publisher()
    try:
        return getattr(publisher, "command_" + arguments.command)(arguments)
    except Exception as error:
        print(contract.redact("Stopped: %s: %s" % (type(error).__name__, error), publisher.secrets))
        return 1


if __name__ == "__main__":
    sys.exit(main())
