import argparse
import ctypes
import errno
import functools
import importlib.util
import os
import re
import shutil
import stat
import sys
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
Busy = contract.Busy
LABEL = "com.coreai-samples.OwnerDistribution.Updater"
TARGET = Path("/Applications") / contract.APP
SETTLE_SECONDS = 2
CHECK_SPACING = 600
DIALOG_SECONDS = 600
RENAME_SWAP = 2
PROC_UID_ONLY = 4
EMPTY = {
    "schema": 1, "gui": False, "checked": 0, "staged": None, "decision": None, "paused": False, "skip": 0,
    "previous": None, "transaction": None, "result": "",
}


@functools.lru_cache(maxsize=1)
def system():
    library = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
    library.proc_listpids.argtypes = [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_int]
    library.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
    library.renamex_np.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    return library


def user_pids():
    width = ctypes.sizeof(ctypes.c_int)
    needed = system().proc_listpids(PROC_UID_ONLY, os.getuid(), None, 0)
    if needed <= 0:
        raise Refusal("the process list is unavailable")
    buffer = (ctypes.c_int * (needed // width + 1024))()
    filled = system().proc_listpids(PROC_UID_ONLY, os.getuid(), buffer, ctypes.sizeof(buffer))
    if filled <= 0 or filled >= ctypes.sizeof(buffer):
        raise Refusal("the process list is unavailable")
    return [pid for pid in buffer[: filled // width] if pid > 0]


def pid_path(pid, runner=contract.run):
    buffer = ctypes.create_string_buffer(4096)
    if system().proc_pidpath(pid, buffer, ctypes.sizeof(buffer)) > 0:
        return os.fsdecode(buffer.value)
    return unresolved_path(pid, ctypes.get_errno(), runner)


def unresolved_path(pid, code, runner=contract.run):
    if code == errno.ESRCH:
        return None
    if code != errno.ENOENT:
        raise Refusal("the executable of a running process is unknown")
    result = runner(["/bin/ps", "-ww", "-o", "comm=", "-p", str(int(pid))], timeout=30, env=None, cwd=None)
    lines = (result.stdout or "").split("\n")
    if len(lines) == 2 and lines[1] == "":
        lines.pop()
    path = lines[0].rstrip(" ") if len(lines) == 1 else ""
    parts = path.split("/")
    if (
        result.returncode != 0 or not os.path.isabs(path) or not parts[-1]
        or "." in parts or ".." in parts or any(mark in path for mark in ("\0", "\r", "\t"))
    ):
        raise Refusal("the executable of a running process is unknown")
    return path


def swap(first, second):
    if system().renamex_np(os.fsencode(str(first)), os.fsencode(str(second)), RENAME_SWAP) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


class Updater:
    def __init__(self, home=None, target=TARGET, runner=contract.run, out=None, pids=user_pids, path_of=pid_path,
                 sleep=time.sleep, now=time.time, ask=None, uid=None):
        self.home = Path(home) if home else Path.home()
        self.root = self.home / contract.SUPPORT / "updater"
        self.updates = self.root / "updates.noindex"
        self.staged = self.updates / "staged" / contract.APP
        self.previous = self.updates / "previous" / contract.APP
        self.retired = self.updates / "retired"
        self.target = Path(target)
        self.runner = runner
        self.out = out or sys.stdout
        self.pids = pids
        self.path_of = path_of
        self.sleep = sleep
        self.now = now
        self.ask = ask or self.dialog
        self.uid = os.getuid() if uid is None else uid
        self.secrets = []
        self.tools = contract.Tools(runner, self.secrets)
        self.config = None
        self.github = None

    def configure(self, config=None):
        config = contract.load_json(self.root / "config.json") if config is None else config
        if config is None:
            return None
        contract.check_config(config)
        self.secrets[:] = contract.private_values(config)
        self.tools.env = dict(os.environ, GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1", NO_COLOR="1")
        self.github = contract.GitHub(self.tools, config["gh"])
        self.config = config
        return config

    def lock(self):
        return contract.locked(self.root / "lock")

    def load(self):
        data = contract.load_json(self.root / "state.json")
        if data is None:
            return dict(EMPTY)
        if not isinstance(data, dict) or data.get("schema") != 1:
            raise Refusal("the updater state has an unknown format")
        return dict(EMPTY, **data)

    def save(self, state):
        contract.write_json(self.root / "state.json", state)

    def note(self, state, message):
        if state.get("result") != message:
            contract.log(self.out, "updater", message, self.secrets)
        state["result"] = message

    def service(self):
        result = self.runner(["/bin/launchctl", "print", "gui/%d/%s" % (self.uid, contract.SERVICE)], timeout=30, env=None, cwd=None)
        if result.returncode == 113:
            return False, None, "not loaded"
        fields = {}
        for line in (result.stdout or "").splitlines():
            match = re.fullmatch(r"\t([a-z ]+) = (.*)", line)
            if match and match.group(1) not in fields:
                fields[match.group(1)] = match.group(2).strip()
        state, pid, active = fields.get("state"), fields.get("pid"), fields.get("active count", "0")
        if (
            result.returncode != 0 or state is None or not contract.NUMBER.fullmatch(active)
            or (pid is not None and not contract.NUMBER.fullmatch(pid))
        ):
            raise Refusal("the integration service state is unknown")
        return state != "not running" or pid is not None or active != "0", int(pid) if pid else None, state

    def running(self, bundles):
        roots = [os.path.realpath(str(bundle)) for bundle in bundles]
        found = []
        for pid in self.pids():
            path = self.path_of(pid)
            if path is not None and any((os.path.realpath(path) + os.sep).startswith(root + os.sep) for root in roots):
                found.append(pid)
        return found

    def observe(self):
        busy, service_pid, _ = self.service()
        found = self.running([self.target, self.staged, self.previous])
        return busy or bool(found), [pid for pid in found if pid != service_pid]

    def ensure_idle(self):
        try:
            busy = self.observe()[0]
        except Refusal as error:
            raise Busy("the process state is unknown (%s)" % error)
        if busy:
            raise Busy("Core AI Tools or its integration service is still running")

    def installed(self):
        return contract.bundle_version(self.target) if os.path.lexists(self.target) else None

    def check(self, state):
        installed = self.installed()
        if installed is None:
            self.note(state, "Core AI Tools is not installed at the target path; nothing is updated")
            return
        if state["staged"] and state["staged"]["version"] <= installed:
            self.discard(state)
        contract.verify_destination(self.github, self.config)
        releases = self.github.pages("repos/%s/releases?per_page=100" % self.config["release_repository"])
        published = [number for number, release in contract.managed(releases)
                     if release.get("draft") is False and release.get("prerelease") is False]
        if not published or published[-1] <= max(installed, state["skip"]):
            self.note(state, "up to date at version %d" % installed)
            return
        if not (state["staged"] and state["staged"]["version"] == published[-1] and self.staged.is_dir()):
            self.stage(state, published[-1])

    def stage(self, state, version):
        team = self.config["team_id"]
        downloads = self.updates / "downloads"
        shutil.rmtree(downloads, ignore_errors=True)
        downloads.mkdir(mode=0o700, parents=True)
        try:
            if os.stat(downloads).st_dev != os.stat(self.target).st_dev:
                raise Refusal("the update folder and the installed app are on different volumes")
            self.github.download("mac-%d" % version, self.config["release_repository"], [contract.MANIFEST, contract.DMG], downloads)
            manifest = contract.check_manifest(contract.load_json(downloads / contract.MANIFEST), version, team, True)
            contract.verify_image(self.tools, downloads / contract.DMG, team, manifest)
            (downloads / "app").mkdir()
            contract.extract(self.tools, downloads / contract.DMG, manifest, team, downloads / "app" / contract.APP, downloads / "mount")
            self.discard(state)
            os.rename(downloads / "app", self.staged.parent)
        finally:
            shutil.rmtree(downloads, ignore_errors=True)
        state["staged"] = {"version": version, "source": manifest["source_sha"]}
        self.note(state, "version %d from source %s is ready to install" % (version, manifest["source_sha"][:12]))

    def discard(self, state):
        if os.path.lexists(self.staged.parent):
            shutil.rmtree(self.staged.parent)
        state["staged"] = None
        state["decision"] = None

    def unfence(self, mode, candidate):
        if Path(candidate) not in (self.staged, self.previous):
            raise Refusal("the update journal names an unexpected copy")
        for executable in (self.target / contract.EXECUTABLE, Path(candidate) / contract.EXECUTABLE):
            try:
                info = os.lstat(executable)
            except FileNotFoundError:
                continue
            if stat.S_ISREG(info.st_mode) and not info.st_mode & 0o111:
                os.chmod(executable, mode)

    def replace(self, state, candidate, version, kind):
        team = self.config["team_id"]
        current = self.installed()
        if current is None:
            raise Refusal("Core AI Tools is not installed at the target path")
        if kind == "install" and version <= current:
            raise Refusal("version %d is not newer than the installed version %d" % (version, current))
        if os.stat(candidate).st_dev != os.stat(self.target).st_dev:
            raise Refusal("the update and the installed app are on different volumes")
        if contract.service_definition(candidate) != contract.service_definition(self.target):
            raise Refusal("the integration service definition changed; migrate manually instead")
        self.ensure_idle()
        self.tools.call(
            ["/usr/bin/codesign", "--verify", "--strict", "-R=" + contract.requirement(team, contract.BUNDLE_ID), self.target],
            "installed app signature check", timeout=1800)
        contract.verify_app(self.tools, candidate, team, version)
        executable = self.target / contract.EXECUTABLE
        info = os.lstat(executable)
        if not stat.S_ISREG(info.st_mode) or not info.st_mode & 0o111:
            raise Refusal("the installed executable is not a runnable regular file")
        mode = stat.S_IMODE(info.st_mode)
        state["transaction"] = {"kind": kind, "phase": "fenced", "mode": mode, "candidate": str(candidate), "from": current, "to": version}
        try:
            self.save(state)
        except BaseException:
            state["transaction"] = None
            raise
        try:
            os.chmod(executable, mode & ~0o111)
            self.sleep(SETTLE_SECONDS)
            self.ensure_idle()
            swap(self.target / "Contents", Path(candidate) / "Contents")
        except BaseException:
            self.unfence(mode, candidate)
            if self.holds(current):
                state["transaction"] = None
            self.save(state)
            raise
        try:
            state["transaction"]["phase"] = "swapped"
            self.save(state)
            if contract.bundle_version(self.target) != version:
                raise Refusal("the replaced app reports an unexpected version")
            try:
                started = self.running([candidate])
            except Refusal as error:
                raise Busy("the process state is unknown after the swap (%s)" % error)
            if started:
                raise Busy("a process started from the previous version during the update")
        except BaseException:
            self.rollback(state, mode, candidate)
            raise
        self.unfence(mode, candidate)
        self.finish(state, state["transaction"])

    def rollback(self, state, mode, candidate):
        transaction = state["transaction"]
        try:
            swap(self.target / "Contents", Path(candidate) / "Contents")
        except OSError:
            self.unfence(mode, candidate)
            self.finish(state, transaction)
            self.note(state, "the rollback failed; version %d stays installed" % transaction["to"])
            self.save(state)
            return
        self.unfence(mode, candidate)
        state["transaction"] = None
        self.save(state)

    def finish(self, state, transaction):
        done = dict(state, transaction=None, previous={"version": transaction["from"]})
        if transaction["kind"] == "install":
            self.rotate(transaction)
            done.update(staged=None, decision=None)
        else:
            done["skip"] = max(state["skip"], transaction["from"])
        verb = "installed" if transaction["kind"] == "install" else "restored"
        self.note(done, "%s version %d; version %d is kept for restore" % (verb, transaction["to"], transaction["from"]))
        self.save(done)
        state.update(done)

    def rotate(self, transaction):
        if self.located(transaction["from"]):
            if os.path.lexists(self.previous.parent):
                if os.path.lexists(self.retired):
                    shutil.rmtree(self.retired)
                os.rename(self.previous.parent, self.retired)
            os.rename(self.staged.parent, self.previous.parent)
        shutil.rmtree(self.retired, ignore_errors=True)

    def located(self, version):
        try:
            for folder in (self.staged.parent, self.previous.parent, self.retired):
                if os.path.lexists(folder) and not stat.S_ISDIR(os.lstat(folder).st_mode):
                    raise Refusal("%s is not a folder" % folder.name)
            staged = contract.bundle_version(self.staged) if os.path.lexists(self.staged) else None
            if staged == version or (
                staged is None and os.path.lexists(self.previous) and contract.bundle_version(self.previous) == version
            ):
                return staged is not None
        except Refusal:
            pass
        raise Refusal(
            "updates.noindex does not hold version %d where the update journal expects it, so nothing was moved or deleted; "
            "put that copy back in updates.noindex/previous, or reset the updater as described under Disable and uninstall "
            "and run setup again" % version)

    def holds(self, version):
        try:
            return self.installed() == version
        except Refusal:
            return False

    def journal(self, transaction):
        kind = transaction.get("kind") if isinstance(transaction, dict) else None
        candidate = self.staged if kind == "install" else self.previous if kind == "restore" else None
        numbers = [transaction.get(key) for key in ("from", "to", "mode")] if candidate else []
        if not (
            numbers and all(type(number) is int and number >= 0 for number in numbers)
            and transaction["from"] != transaction["to"] and transaction["mode"] & 0o111 and transaction["mode"] <= 0o7777
            and transaction.get("phase") in ("fenced", "swapped") and transaction.get("candidate") == str(candidate)
        ):
            raise Refusal(
                "the update journal is not recognized, so nothing was changed; check the app at the target path, "
                "then reset the updater as described under Disable and uninstall and run setup again")
        return candidate

    def recover(self, state):
        transaction = state.get("transaction")
        if not transaction:
            return
        try:
            candidate = self.journal(transaction)
            self.unfence(transaction["mode"], candidate)
            try:
                version = self.installed()
            except Refusal:
                version = None
            if version == transaction["to"]:
                self.finish(state, transaction)
                return
            if version == transaction["from"]:
                state["transaction"] = None
                self.note(state, "an interrupted %s left version %d in place" % (transaction["kind"], version))
            else:
                self.note(state, "the app at the target path needs attention; updates are stopped")
        except Refusal as error:
            self.note(state, "updates are stopped: %s" % error)
        except OSError as error:
            self.note(state, "the interrupted %s of version %d is not finished: %s; it is retried at the next run" % (
                transaction["kind"], transaction["to"], contract.describe(error)))
        self.save(state)

    def install(self, state):
        staged = state["staged"]
        try:
            self.replace(state, self.staged, staged["version"], "install")
        except (Refusal, OSError) as error:
            if state["transaction"]:
                self.recover(state)
                return "unfinished" if state["transaction"] or state["staged"] else "installed"
            if isinstance(error, Busy):
                self.note(state, "version %d waits: %s; it stays queued, also across logout, until the app and the integration service have exited" % (
                    staged["version"], error))
                return "waiting"
            if isinstance(error, Refusal):
                self.discard(state)
                self.note(state, "version %d was not installed: %s" % (staged["version"], error))
                return "refused"
            state["decision"] = None
            self.note(state, "version %d was not installed: %s; it is offered again after the next quit" % (
                staged["version"], contract.describe(error)))
            return "refused"
        return "installed"

    def dialog(self, version):
        script = (
            'display dialog "Core AI Tools %d is ready. Install it now, or choose Later to keep using the current version. '
            'If App Integration is in use, the installation waits until its service has exited, for example after you log out." '
            'with title "Core AI Tools update" buttons {"Later", "Install"} default button "Later" cancel button "Later" '
            'giving up after %d' % (version, DIALOG_SECONDS)
        )
        result = self.runner(["/usr/bin/osascript", "-e", script], timeout=DIALOG_SECONDS + 60, env=None, cwd=None)
        return result.returncode == 0 and "button returned:Install" in result.stdout and "gave up:true" not in result.stdout

    def command_tick(self, arguments):
        if self.configure() is None:
            return 0
        offer = None
        with self.lock():
            state = self.load()
            self.recover(state)
            if state["transaction"] or state["paused"]:
                return 0
            try:
                gui = self.observe()[1]
            except Refusal as error:
                self.note(state, "no action while the process state is unknown: %s" % error)
                self.save(state)
                return 0
            launched, quit = bool(gui) and not state["gui"], not gui and state["gui"]
            state["gui"] = bool(gui)
            if launched and self.now() - state["checked"] >= CHECK_SPACING:
                state["checked"] = int(self.now())
                try:
                    self.check(state)
                except (Refusal, OSError) as error:
                    self.note(state, "the update check failed: %s" % contract.describe(error))
            if state["staged"] and state["decision"] == "install":
                self.install(state)
            elif state["staged"] and quit:
                offer = state["staged"]["version"]
            self.save(state)
        if offer is None:
            return 0
        accepted = self.ask(offer)
        with self.lock():
            state = self.load()
            if state["staged"] and state["staged"]["version"] == offer and not state["paused"] and not state["transaction"]:
                state["decision"] = "install" if accepted else "later"
                self.note(state, "version %d: %s" % (offer, "installation approved" if accepted else "postponed"))
                if accepted:
                    self.install(state)
                self.save(state)
        return 0

    def operate(self, action):
        if self.configure() is None:
            print("The updater is not configured; nothing was changed.")
            return 1
        with self.lock():
            state = self.load()
            self.recover(state)
            if state["transaction"]:
                print(contract.redact(state["result"], self.secrets))
                return 1
            code = action(state)
            self.save(state)
        print(contract.redact(state["result"], self.secrets))
        return code

    def command_check(self, arguments):
        def action(state):
            self.check(state)
            return 0
        return self.operate(action)

    def command_install(self, arguments):
        def action(state):
            if state["paused"]:
                self.note(state, "updates are on hold; run resume first")
                return 1
            if not state["staged"]:
                self.check(state)
            if not state["staged"]:
                return 0
            state["decision"] = "install"
            return 0 if self.install(state) in ("waiting", "installed") else 1
        return self.operate(action)

    def command_restore(self, arguments):
        def action(state):
            if not (state["previous"] and self.previous.is_dir()):
                self.note(state, "no previous version is kept")
                return 1
            try:
                self.replace(state, self.previous, state["previous"]["version"], "restore")
            except (Refusal, OSError) as error:
                if state["transaction"]:
                    self.recover(state)
                else:
                    self.note(state, "the previous version was not restored: %s" % contract.describe(error))
                return 1
            return 0
        return self.operate(action)

    def command_hold(self, arguments):
        def action(state):
            state["paused"] = True
            state["decision"] = None
            self.note(state, "updates are on hold")
            return 0
        return self.operate(action)

    def command_resume(self, arguments):
        def action(state):
            state["paused"] = False
            self.note(state, "updates are resumed")
            return 0
        return self.operate(action)

    def command_status(self, arguments):
        try:
            configured = self.configure() is not None
            state = self.load()
            installed = self.installed()
        except Refusal as error:
            print("updater: unreadable (%s)" % error)
            return 1
        try:
            busy, _, service = self.service()
            gui = self.observe()[1]
            processes = "app %s; integration service %s (launchctl state: %s)" % (
                "running" if gui else "not running", "busy" if busy else "idle", service)
        except Refusal as error:
            processes = "unknown (%s)" % error
        staged = state["staged"]
        checked = state["checked"]
        lines = [
            "updater: %s" % ("configured" if configured else "not configured; no update starts"),
            "agent: %s" % ("installed" if (self.home / "Library/LaunchAgents" / (LABEL + ".plist")).is_file() else "not installed"),
            "installed version: %s" % (installed if installed is not None else "none at the target path"),
            "staged version: %s" % ("%d (source %s, decision %s)" % (staged["version"], staged["source"][:12], state["decision"] or "pending") if staged else "none"),
            "previous version kept: %s" % (state["previous"]["version"] if state["previous"] else "none"),
            "hold: %s" % ("on" if state["paused"] else "off"),
            "skipped through version: %s" % (state["skip"] or "none"),
            "last check: %s" % (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(checked)) if checked else "never"),
            "last result: %s" % (state["result"] or "none"),
            "processes: %s" % processes,
        ]
        print(contract.redact("\n".join(lines), self.secrets))
        return 0

    def command_setup(self, arguments):
        gh = arguments.gh or shutil.which("gh") or ""
        config = {
            "schema": 1, "team_id": arguments.team_id, "release_repository": arguments.release_repo,
            "release_repository_id": arguments.release_repo_id, "gh": os.path.abspath(gh) if gh else "",
        }
        try:
            if not 30 <= arguments.interval <= 3600:
                raise Refusal("the interval must be between 30 and 3600 seconds")
            self.configure(config)
            if not os.access(config["gh"], os.X_OK):
                raise Refusal("gh was not found; pass --gh")
            contract.verify_destination(self.github, config)
            contract.write_json(self.root / "config.json", config)
            outcome = contract.install_agent(
                self.tools, self.home, LABEL, ["contract.py", "update.py"], ["tick"], arguments.interval, "Standard",
                not arguments.no_load)
        except (Refusal, OSError) as error:
            print("Setup stopped: %s" % contract.redact(contract.describe(error), self.secrets))
            return 1
        print(contract.redact("Updater configured. Agent %s." % outcome, self.secrets))
        return 0


def parser():
    result = argparse.ArgumentParser(prog="update.py", description="Owner-only updater of Core AI Tools in /Applications.")
    commands = result.add_subparsers(dest="command", required=True)
    setup = commands.add_parser("setup", help="write the local configuration and install the updater agent")
    setup.add_argument("--release-repo", required=True, metavar="OWNER/NAME", help="private release repository of the source owner")
    setup.add_argument("--release-repo-id", required=True, type=int, metavar="ID", help="numeric ID of that repository")
    setup.add_argument("--team-id", required=True, metavar="TEAM", help="Developer ID team ID of the releases")
    setup.add_argument("--gh", metavar="PATH", help="gh executable (default: gh on PATH)")
    setup.add_argument("--interval", type=int, default=60, metavar="SECONDS", help="agent interval (default 60)")
    setup.add_argument("--no-load", action="store_true", help="write the agent without loading it")
    commands.add_parser("status", help="show versions, decisions and process state")
    commands.add_parser("check", help="look for a newer release now and stage it")
    commands.add_parser("install", help="install the staged release now, or queue it until the app and the service exit")
    commands.add_parser("restore", help="swap the previous version back in when nothing is running")
    commands.add_parser("hold", help="stop offering and installing updates")
    commands.add_parser("resume", help="offer updates again")
    commands.add_parser("tick", help="one agent run")
    return result


def main(argv=None):
    arguments = parser().parse_args(argv)
    updater = Updater()
    try:
        return getattr(updater, "command_" + arguments.command)(arguments)
    except Busy as error:
        print(contract.redact(str(error), updater.secrets))
        return 0 if arguments.command == "tick" else 1
    except (Refusal, OSError) as error:
        print(contract.redact("Stopped: %s" % contract.describe(error), updater.secrets))
        return 1
    except Exception as error:
        print(contract.redact("Stopped: %s: %s" % (type(error).__name__, error), updater.secrets))
        return 1


if __name__ == "__main__":
    sys.exit(main())
