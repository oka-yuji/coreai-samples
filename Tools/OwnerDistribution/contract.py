import contextlib
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import time
from pathlib import Path

SOURCE = "oka-yuji/coreai-samples"
SOURCE_URL = "https://github.com/" + SOURCE + ".git"
BRANCH = "main"
BUNDLE_ID = "com.coreai-samples.DemoApp"
APP = "Core AI Tools.app"
EXECUTABLE = "Contents/MacOS/CoreAISamples"
SERVICE = "com.coreai-samples.DemoApp.LocalTools"
SERVICE_PLIST = "Contents/Library/LaunchAgents/" + SERVICE + ".plist"
DMG = "CoreAITools.dmg"
MANIFEST = "CoreAITools.json"
VOLUME = "Core AI Tools"
SUPPORT = "Library/Application Support/CoreAIToolsOwnerDistribution"
CACHES = "Library/Caches/CoreAIToolsOwnerDistribution/publisher"
LOGS = "Library/Logs/CoreAIToolsOwnerDistribution"
PYTHON = "/usr/bin/python3"
TAG = re.compile(r"mac-([1-9][0-9]{0,8})")
SHA = re.compile(r"[0-9a-f]{40}")
TEAM = re.compile(r"[A-Z0-9]{10}")
NUMBER = re.compile(r"[0-9]{1,9}")
REPOSITORY = re.compile(r"([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9._-]{1,100})")
INNER = ("schema", "tag", "version", "source_repository", "source_sha", "bundle_id", "team_id")
OUTER = INNER + ("dmg_sha256", "dmg_size")


class Refusal(Exception):
    pass


class Busy(Refusal):
    pass


def run(argv, timeout=900, env=None, cwd=None):
    try:
        return subprocess.run(
            argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            encoding="utf-8", errors="replace", timeout=timeout, env=env, cwd=cwd)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(argv, 124, "", "timed out")
    except OSError as error:
        return subprocess.CompletedProcess(argv, 127, "", error.strerror or "could not start")


def redact(text, secrets=()):
    for value in sorted({str(item) for item in secrets if item}, key=len, reverse=True):
        text = re.sub(re.escape(value), "[private]", text, flags=re.IGNORECASE)
    home = str(Path.home())
    return text.replace(home, "~") if len(home) > 1 else text


def describe(error):
    if isinstance(error, OSError):
        return error.strerror or type(error).__name__
    return str(error)


def log(stream, role, message, secrets=()):
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    stream.write("%s %s: %s\n" % (stamp, role, redact(message, secrets)))
    stream.flush()


class Tools:
    def __init__(self, runner=run, secrets=None, env=None):
        self.runner = runner
        self.secrets = [] if secrets is None else secrets
        self.env = env

    def call(self, argv, step, timeout=900, cwd=None):
        result = self.runner([str(item) for item in argv], timeout=timeout, env=self.env, cwd=cwd)
        if result.returncode != 0:
            raise Refusal("%s failed (exit %d)%s" % (step, result.returncode, self.detail(result)))
        return result.stdout or ""

    def detail(self, result):
        lines = [line.strip() for line in ((result.stderr or "") + "\n" + (result.stdout or "")).splitlines()]
        lines = [line for line in lines if line]
        picked = [line for line in lines if "error" in line.lower()][:3] or lines[-1:]
        text = redact(" | ".join(picked), self.secrets)[:400]
        return ": " + text if text else ""


def load_json(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        raise Refusal("%s is unreadable" % Path(path).name)


def write_json(path, data, mode=0o600):
    path = Path(path)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temporary = path.with_name(".%s.%d.tmp" % (path.name, os.getpid()))
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2, sort_keys=True)
        handle.write("\n")
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(temporary, mode)
    os.replace(temporary, path)


@contextlib.contextmanager
def locked(path):
    Path(path).parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    descriptor = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise Busy("another operation holds the lock")
        yield
    finally:
        os.close(descriptor)


def check_config(data):
    if not isinstance(data, dict) or data.get("schema") != 1:
        raise Refusal("the configuration is missing or has an unknown format")
    team = data.get("team_id")
    repository = data.get("release_repository")
    identifier = data.get("release_repository_id")
    match = REPOSITORY.fullmatch(repository) if isinstance(repository, str) else None
    if not (isinstance(team, str) and TEAM.fullmatch(team)):
        raise Refusal("the team ID must be 10 uppercase letters or digits")
    if not match or match.group(1).lower() != SOURCE.split("/")[0] or repository.lower() == SOURCE:
        raise Refusal("the release repository must be another repository of the source owner")
    if type(identifier) is not int or identifier <= 0:
        raise Refusal("the release repository ID must be a positive number")
    if not (isinstance(data.get("gh"), str) and os.path.isabs(data["gh"])):
        raise Refusal("the gh path must be absolute")
    return data


def private_values(config):
    repository = config["release_repository"]
    identifier = str(config["release_repository_id"])
    return [config["team_id"], repository, repository.split("/")[1]] + ([identifier] if len(identifier) >= 6 else [])


class GitHub:
    def __init__(self, tools, gh):
        self.tools = tools
        self.gh = gh

    def api(self, path):
        return self.decode(self.tools.call([self.gh, "api", path], "GitHub request", timeout=120))[0]

    def pages(self, path):
        values = self.decode(self.tools.call([self.gh, "api", "--paginate", path], "GitHub request", timeout=300))
        if not all(isinstance(value, list) for value in values):
            raise Refusal("GitHub returned an unexpected list")
        return [item for value in values for item in value]

    def download(self, tag, repository, names, directory):
        argv = [self.gh, "release", "download", tag, "--repo", repository, "--dir", directory]
        for name in names:
            argv += ["--pattern", name]
        self.tools.call(argv, "release download", timeout=3600)

    @staticmethod
    def decode(text):
        decoder = json.JSONDecoder()
        values = []
        index = 0
        try:
            while True:
                while index < len(text) and text[index].isspace():
                    index += 1
                if index == len(text):
                    break
                value, index = decoder.raw_decode(text, index)
                values.append(value)
        except ValueError:
            raise Refusal("GitHub returned unreadable data")
        if not values:
            raise Refusal("GitHub returned no data")
        return values


def verify_destination(github, config):
    source = github.api("repos/" + SOURCE)
    target = github.api("repositories/%d" % config["release_repository_id"])
    if not (isinstance(source, dict) and isinstance(target, dict)):
        raise Refusal("GitHub returned an unexpected repository")
    owner = (source.get("owner") or {}).get("id")
    if not (
        type(owner) is int
        and str(source.get("full_name", "")).lower() == SOURCE
        and target.get("id") == config["release_repository_id"]
        and str(target.get("full_name", "")).lower() == config["release_repository"].lower()
        and target.get("private") is True
        and (target.get("owner") or {}).get("id") == owner
        and target.get("archived") is not True
        and target.get("id") != source.get("id")
    ):
        raise Refusal("the release repository is not the approved private repository of the source owner")
    return source


def managed(releases):
    found = []
    for release in releases:
        match = TAG.fullmatch(str(release.get("tag_name", ""))) if isinstance(release, dict) else None
        if match:
            found.append((int(match.group(1)), release))
    return sorted(found, key=lambda item: item[0])


def inner_manifest(version, source_sha, team):
    return {
        "schema": 1, "tag": "mac-%d" % version, "version": version, "source_repository": SOURCE,
        "source_sha": source_sha, "bundle_id": BUNDLE_ID, "team_id": team,
    }


def check_manifest(data, version, team, outer):
    if not isinstance(data, dict) or set(data) != set(OUTER if outer else INNER):
        raise Refusal("the release manifest has an unexpected format")
    sha = data["source_sha"]
    if (
        not (isinstance(sha, str) and SHA.fullmatch(sha))
        or type(data["schema"]) is not int
        or type(data["version"]) is not int
        or {key: data[key] for key in INNER} != inner_manifest(version, sha, team)
    ):
        raise Refusal("the release manifest does not match the tag, team or source")
    if outer and not (
        isinstance(data["dmg_sha256"], str)
        and re.fullmatch(r"[0-9a-f]{64}", data["dmg_sha256"])
        and type(data["dmg_size"]) is int
        and data["dmg_size"] > 0
    ):
        raise Refusal("the release manifest has no valid disk image digest")
    return data


def requirement(team, identifier=None):
    text = (
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and "
        'certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "%s"' % team
    )
    return 'identifier "%s" and %s' % (identifier, text) if identifier else text


def read_plist(path):
    try:
        with open(path, "rb") as handle:
            data = plistlib.load(handle)
    except (OSError, ValueError):
        raise Refusal("%s is missing or unreadable" % Path(path).name)
    if not isinstance(data, dict):
        raise Refusal("%s has an unexpected format" % Path(path).name)
    return data


def bundle_version(app):
    app = Path(app)
    if app.is_symlink() or not app.is_dir():
        raise Refusal("the app is missing or is a symbolic link")
    info = read_plist(app / "Contents/Info.plist")
    version = info.get("CFBundleVersion")
    if (
        info.get("CFBundleIdentifier") != BUNDLE_ID
        or info.get("CFBundleExecutable") != Path(EXECUTABLE).name
        or not (isinstance(version, str) and NUMBER.fullmatch(version))
    ):
        raise Refusal("the app identifier, executable or version does not match")
    return int(version)


def service_definition(app):
    data = read_plist(Path(app) / SERVICE_PLIST)
    if data.get("Label") != SERVICE or data.get("BundleProgram") != EXECUTABLE or SERVICE not in (data.get("MachServices") or {}):
        raise Refusal("the integration service definition does not match")
    return data


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_image(tools, image, team, manifest):
    image = Path(image)
    if image.stat().st_size != manifest["dmg_size"] or sha256(image) != manifest["dmg_sha256"]:
        raise Refusal("the disk image does not match the manifest")
    tools.call(["/usr/bin/codesign", "--verify", "--strict", "-R=" + requirement(team), image], "disk image signature check")
    tools.call(
        ["/usr/sbin/spctl", "--assess", "--type", "open", "--context", "context:primary-signature", image],
        "disk image Gatekeeper check")
    tools.call(["/usr/bin/xcrun", "stapler", "validate", image], "disk image ticket check")


def verify_app(tools, app, team, version):
    if bundle_version(app) != version:
        raise Refusal("the app version does not match the release")
    service_definition(app)
    tools.call(
        ["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=" + requirement(team, BUNDLE_ID), app],
        "app signature check", timeout=1800)
    tools.call(["/usr/sbin/spctl", "--assess", "--type", "execute", app], "app Gatekeeper check", timeout=1800)
    tools.call(["/usr/bin/xcrun", "stapler", "validate", app], "app ticket check")


def extract(tools, image, manifest, team, destination, mount):
    Path(mount).mkdir(mode=0o700)
    tools.call(
        ["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, image],
        "disk image mount", timeout=600)
    try:
        names = sorted(name for name in os.listdir(mount) if not name.startswith("."))
        if names != sorted([APP, MANIFEST]):
            raise Refusal("the disk image has unexpected content")
        inner = check_manifest(load_json(Path(mount) / MANIFEST), manifest["version"], team, False)
        if any(inner[key] != manifest[key] for key in INNER):
            raise Refusal("the manifests inside and outside the disk image differ")
        tools.call(["/usr/bin/ditto", Path(mount) / APP, destination], "app copy", timeout=1800)
    finally:
        for flags in ([], ["-force"]):
            if tools.runner(["/usr/bin/hdiutil", "detach", *flags, str(mount)], timeout=120, env=tools.env, cwd=None).returncode == 0:
                break
    verify_app(tools, destination, team, manifest["version"])
    return Path(destination)


def install_agent(tools, home, label, scripts, arguments, interval, process_type, load):
    home = Path(home)
    binary = home / SUPPORT / label.rsplit(".", 1)[1].lower() / "bin"
    binary.mkdir(mode=0o700, parents=True, exist_ok=True)
    here = Path(__file__).resolve().parent
    for name in scripts:
        temporary = binary / ("." + name + ".tmp")
        shutil.copyfile(here / name, temporary)
        os.chmod(temporary, 0o600)
        os.replace(temporary, binary / name)
    logs = home / LOGS
    logs.mkdir(mode=0o700, parents=True, exist_ok=True)
    output = str(logs / (label.rsplit(".", 1)[1].lower() + ".log"))
    agent = {
        "Label": label, "ProgramArguments": [PYTHON, "-I", "-B", str(binary / scripts[-1])] + list(arguments),
        "StartInterval": interval, "RunAtLoad": True, "LimitLoadToSessionType": "Aqua", "ProcessType": process_type,
        "StandardOutPath": output, "StandardErrorPath": output,
    }
    path = home / "Library/LaunchAgents" / (label + ".plist")
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name("." + path.name + ".tmp")
    with open(temporary, "wb") as handle:
        plistlib.dump(agent, handle)
    os.chmod(temporary, 0o644)
    os.replace(temporary, path)
    if not load:
        return "written; load it with: launchctl bootstrap gui/%d \"$HOME/Library/LaunchAgents/%s\"" % (os.getuid(), path.name)
    domain = "gui/%d" % os.getuid()
    if tools.runner(["/bin/launchctl", "print", domain + "/" + label], timeout=30, env=tools.env, cwd=None).returncode == 0:
        return "already loaded; the copied scripts are used from the next run, and a new interval after the next login"
    tools.call(["/bin/launchctl", "bootstrap", domain, path], "agent loading", timeout=60)
    return "loaded"
