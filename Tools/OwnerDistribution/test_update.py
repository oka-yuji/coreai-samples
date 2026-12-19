import argparse
import contextlib
import errno
import hashlib
import importlib.util
import io
import json
import os
import plistlib
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent


def load(name):
    spec = importlib.util.spec_from_file_location("owner_update_under_test", HERE / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


update = load("update")
contract = update.contract
TEAM = "TEAM000001"
OTHER_TEAM = "TEAM000002"
REPOSITORY = "oka-yuji/fixture-releases"
REPOSITORY_ID = 900000001
SOURCE_SHA = "1" * 40
RUNNING = "gui/501/x = {\n\tactive count = 1\n\tstate = running\n\tpid = 4242\n}\n"
IDLE = "gui/501/x = {\n\tactive count = 0\n\tstate = not running\n\tendpoints = {\n\t\tstate = active\n\t}\n}\n"
STOPPING = ("kill", "pkill", "killall", "bootout", "unload", "remove", "disable", "kickstart", "unregister")


class Crash(BaseException):
    pass


def completed(argv, code=0, out="", err=""):
    return subprocess.CompletedProcess(argv, code, out, err)


def make_app(path, version, team=TEAM, identifier=None):
    contents = Path(path) / "Contents"
    for folder in ("MacOS", "_CodeSignature", "Library/LaunchAgents"):
        (contents / folder).mkdir(parents=True)
    executable = contents / "MacOS/CoreAISamples"
    executable.write_bytes(b"version %d" % version)
    executable.chmod(0o755)
    (contents / "_CodeSignature/team").write_text(team)
    info = {"CFBundleIdentifier": identifier or contract.BUNDLE_ID, "CFBundleVersion": str(version), "CFBundleExecutable": "CoreAISamples"}
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    service = {
        "Label": contract.SERVICE, "BundleProgram": contract.EXECUTABLE,
        "ProgramArguments": ["CoreAISamples", "--local-tools-service"], "MachServices": {contract.SERVICE: True},
    }
    (Path(path) / contract.SERVICE_PLIST).write_bytes(plistlib.dumps(service))


def version_of(app):
    return int(plistlib.loads((Path(app) / "Contents/Info.plist").read_bytes())["CFBundleVersion"])


class Machine:
    def __init__(self, root):
        self.root = root
        self.home = root / "home"
        self.target = root / "Applications" / contract.APP
        make_app(self.target, 319)
        self.gh = root / "bin" / "gh"
        self.gh.parent.mkdir()
        self.gh.write_text("")
        self.gh.chmod(0o755)
        self.kept = {
            self.home / "Library/Application Support" / contract.BUNDLE_ID / "Models/model.bin": b"weights",
            self.home / "Library/Preferences" / (contract.BUNDLE_ID + ".plist"): b"integration settings",
        }
        for path, data in self.kept.items():
            path.parent.mkdir(parents=True)
            path.write_bytes(data)
        self.service = (113, "")
        self.processes = {}
        self.calls = []
        self.answers = []
        self.releases = []
        self.assets = {}
        self.images = {}
        self.clock = 1000000
        self.during_settle = None
        self.out = io.StringIO()
        self.destination = {"id": REPOSITORY_ID, "full_name": REPOSITORY, "private": True, "archived": False, "owner": {"id": 7}}
        self.updates = self.home / contract.SUPPORT / "updater/updates.noindex"

    def configure(self):
        config = {"schema": 1, "team_id": TEAM, "release_repository": REPOSITORY, "release_repository_id": REPOSITORY_ID, "gh": str(self.gh)}
        contract.write_json(self.home / contract.SUPPORT / "updater/config.json", config)

    def updater(self):
        return update.Updater(
            home=self.home, target=self.target, runner=self.run, out=self.out, pids=self.pids, path_of=self.path_of,
            sleep=self.sleep, now=lambda: self.clock, uid=501)

    def state(self):
        return json.loads((self.home / contract.SUPPORT / "updater/state.json").read_text())

    def launch(self, pid, app):
        info = os.stat(Path(app) / contract.EXECUTABLE)
        self.processes[pid] = (info.st_dev, info.st_ino)

    def pids(self):
        return sorted(self.processes)

    def path_of(self, pid):
        key = self.processes.get(pid)
        for app in (self.target, self.updates / "staged" / contract.APP, self.updates / "previous" / contract.APP):
            executable = app / contract.EXECUTABLE
            if executable.exists() and (os.stat(executable).st_dev, os.stat(executable).st_ino) == key:
                return str(executable)
        return None if key is None else str(self.root / "elsewhere/tool")

    def sleep(self, seconds):
        if self.during_settle:
            self.during_settle()

    def publish(self, version, sign=TEAM, identifier=None, draft=False, app_version=None):
        folder = self.root / ("image-%d-%s-%s-%s" % (version, sign, identifier, app_version))
        make_app(folder / contract.APP, app_version or version, sign, identifier)
        inner = contract.inner_manifest(version, SOURCE_SHA, TEAM)
        (folder / contract.MANIFEST).write_text(json.dumps(inner))
        image = ("fixture-image %s %d %s %s" % (sign, version, identifier, app_version)).encode()
        self.images[hashlib.sha256(image).hexdigest()] = folder
        outer = dict(inner, dmg_sha256=hashlib.sha256(image).hexdigest(), dmg_size=len(image))
        tag = "mac-%d" % version
        self.assets[tag] = {contract.DMG: image, contract.MANIFEST: json.dumps(outer).encode()}
        self.releases.append({"tag_name": tag, "draft": draft, "prerelease": False})

    def signed(self, argv):
        requirement = next(item[3:] for item in argv if item.startswith("-R="))
        path = Path(argv[-1])
        if path.is_dir():
            team = (path / "Contents/_CodeSignature/team").read_text()
            identifier = plistlib.loads((path / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"]
        else:
            team, identifier = path.read_bytes().decode().split()[1], None
        if requirement.startswith("identifier ") and not requirement.startswith('identifier "%s" ' % identifier):
            return False
        return requirement.endswith('leaf[subject.OU] = "%s"' % team)

    def run(self, argv, timeout=900, env=None, cwd=None):
        self.calls.append(list(argv))
        tool = argv[0]
        if tool == "/bin/launchctl" and argv[1] == "print":
            code, text = self.service if argv[2].endswith("/" + contract.SERVICE) else (113, "")
            return completed(argv, code, text, "" if code == 0 else "Could not find service")
        if tool == "/bin/launchctl" and argv[1] == "bootstrap":
            return completed(argv)
        if tool == str(self.gh):
            return self.github(argv)
        if tool == "/usr/bin/codesign" and argv[1] == "--verify":
            if self.signed(argv):
                return completed(argv)
            return completed(argv, 3, "", "test-requirement: code failed to satisfy specified code requirement(s)")
        if tool in ("/usr/sbin/spctl", "/usr/bin/xcrun"):
            return completed(argv)
        if tool == "/usr/bin/hdiutil" and argv[1] == "attach":
            mount = Path(argv[argv.index("-mountpoint") + 1])
            shutil.copytree(self.images[hashlib.sha256(Path(argv[-1]).read_bytes()).hexdigest()], mount, dirs_exist_ok=True)
            return completed(argv)
        if tool == "/usr/bin/hdiutil" and argv[1] == "detach":
            shutil.rmtree(argv[-1])
            Path(argv[-1]).mkdir()
            return completed(argv)
        if tool == "/usr/bin/ditto":
            shutil.copytree(argv[1], argv[2], symlinks=True)
            return completed(argv)
        if tool == "/usr/bin/osascript":
            if self.answers.pop(0):
                return completed(argv, 0, "button returned:Install, gave up:false\n")
            return completed(argv, 1, "", "execution error: User canceled. (-128)")
        raise AssertionError("unexpected command: %s" % argv)

    def github(self, argv):
        if argv[1] == "api" and argv[-1] == "repos/" + contract.SOURCE:
            return completed(argv, 0, json.dumps({"id": 1, "full_name": contract.SOURCE, "owner": {"id": 7}}))
        if argv[1] == "api" and argv[-1] == "repositories/%d" % REPOSITORY_ID:
            return completed(argv, 0, json.dumps(self.destination))
        if argv[1] == "api" and argv[-1] == "repos/%s/releases?per_page=100" % REPOSITORY:
            return completed(argv, 0, json.dumps(self.releases))
        if argv[1:3] == ["release", "download"]:
            if argv[3] not in self.assets:
                return completed(argv, 1, "", "HTTP 404: Not Found (https://api.github.com/repos/%s/releases)" % REPOSITORY)
            directory = Path(argv[argv.index("--dir") + 1])
            for index, item in enumerate(argv):
                if item == "--pattern":
                    (directory / argv[index + 1]).write_bytes(self.assets[argv[3]][argv[index + 1]])
            return completed(argv)
        raise AssertionError("unexpected gh call: %s" % argv)

    def tick(self):
        return self.updater().command_tick(None)

    def stage(self, version=320):
        self.publish(version)
        self.launch(10, self.target)
        self.tick()
        del self.processes[10]

    def approve(self):
        self.answers.append(True)
        self.tick()

    def journal(self, state):
        contract.write_json(self.home / contract.SUPPORT / "updater/state.json", state)

    def layout(self):
        found = {}
        for folder in ("staged", "previous", "retired"):
            app = self.updates / folder / contract.APP
            found[folder] = version_of(app) if app.exists() else None
        return found

    def mode(self, app):
        return stat.S_IMODE(os.stat(Path(app) / contract.EXECUTABLE).st_mode)


class UpdaterTests(unittest.TestCase):
    def setUp(self):
        self.fresh()

    def fresh(self):
        directory = tempfile.TemporaryDirectory(prefix="owner update ")
        self.addCleanup(directory.cleanup)
        self.machine = Machine(Path(directory.name))
        return self.machine

    @contextlib.contextmanager
    def crash_after(self, count):
        events = []

        def wrap(name, function):
            def wrapper(*arguments, **keywords):
                result = function(*arguments, **keywords)
                if events or name == "swap":
                    events.append(name)
                    if len(events) > count:
                        raise Crash(name)
                return result
            return wrapper

        with mock.patch.object(update, "swap", wrap("swap", update.swap)), \
                mock.patch.object(os, "rename", wrap("rename", os.rename)), \
                mock.patch.object(shutil, "rmtree", wrap("rmtree", shutil.rmtree)), \
                mock.patch.object(contract, "write_json", wrap("save", contract.write_json)):
            yield events

    def assert_kept(self, installed, previous):
        machine = self.machine
        state = machine.state()
        self.assertEqual((state["transaction"], state["staged"], state["previous"]), (None, None, {"version": previous}))
        self.assertEqual(machine.layout(), {"staged": None, "previous": previous, "retired": None})
        self.assertEqual(machine.mode(machine.updates / "previous" / contract.APP), 0o755)
        self.assert_untouched(installed)

    def assert_untouched(self, version=319):
        machine = self.machine
        self.assertEqual(version_of(machine.target), version)
        self.assertEqual(stat.S_IMODE(os.stat(machine.target / contract.EXECUTABLE).st_mode), 0o755)
        for path, data in machine.kept.items():
            self.assertEqual(path.read_bytes(), data)
        for call in machine.calls:
            self.assertFalse(set(call) & set(STOPPING), call)
        self.assertNotIn("fixture-releases", machine.out.getvalue())
        self.assertNotIn(TEAM, machine.out.getvalue())

    def test_without_configuration_no_update_starts(self):
        machine = self.machine
        machine.publish(320)
        machine.launch(10, machine.target)
        self.assertEqual(machine.tick(), 0)
        del machine.processes[10]
        self.assertEqual(machine.tick(), 0)
        with mock.patch("builtins.print"):
            self.assertEqual(machine.updater().command_install(None), 1)
        self.assertEqual(machine.calls, [])
        self.assertFalse((machine.home / contract.SUPPORT / "updater/state.json").exists())
        with mock.patch("builtins.print") as printed:
            self.assertEqual(machine.updater().command_status(None), 0)
        self.assertIn("updater: not configured; no update starts", printed.call_args[0][0])
        self.assertFalse((machine.home / contract.SUPPORT).exists())
        self.assert_untouched()

    def test_launch_check_verifies_the_image_before_mounting_and_keeps_the_running_app(self):
        machine = self.machine
        machine.configure()
        machine.publish(320)
        machine.launch(10, machine.target)
        machine.tick()
        self.assertEqual(machine.state()["staged"], {"version": 320, "source": SOURCE_SHA})
        self.assertEqual(version_of(machine.updates / "staged" / contract.APP), 320)
        tools = [(call[0], call[1]) for call in machine.calls]
        attach = tools.index(("/usr/bin/hdiutil", "attach"))
        checks = ("/usr/bin/codesign", "/usr/sbin/spctl", "/usr/bin/xcrun")
        image = [index for index, call in enumerate(machine.calls) if call[-1].endswith(contract.DMG) and call[0] in checks]
        self.assertEqual(len(image), 3)
        self.assertLess(max(image), attach)
        machine.answers.append(True)
        machine.tick()
        self.assert_untouched()

    def test_older_draft_or_unsigned_releases_never_replace_the_app(self):
        machine = self.machine
        machine.configure()
        machine.publish(318)
        machine.publish(321, draft=True)
        machine.launch(10, machine.target)
        machine.tick()
        self.assertIsNone(machine.state()["staged"])
        self.assertFalse(any(call[1:3] == ["release", "download"] for call in machine.calls))
        for sign, identifier, app_version in ((OTHER_TEAM, None, None), (TEAM, "com.example.Other", None), (TEAM, None, 321)):
            machine.releases.clear()
            machine.publish(322, sign=sign, identifier=identifier, app_version=app_version)
            machine.clock += update.CHECK_SPACING
            del machine.processes[10]
            machine.tick()
            machine.launch(10, machine.target)
            machine.tick()
            self.assertIsNone(machine.state()["staged"])
            self.assertIn("the update check failed", machine.state()["result"])
            self.assertFalse((machine.updates / "staged").exists())
        self.assert_untouched()

    def test_later_defers_and_install_waits_until_app_and_service_exit(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        machine.answers.append(False)
        machine.tick()
        self.assertEqual(machine.state()["decision"], "later")
        machine.tick()
        self.assert_untouched()
        machine.service = (0, RUNNING)
        machine.clock += update.CHECK_SPACING
        machine.launch(11, machine.target)
        machine.tick()
        del machine.processes[11]
        machine.approve()
        self.assertEqual(machine.state()["decision"], "install")
        self.assertIn("waits", machine.state()["result"])
        self.assertIn("stays queued, also across logout", machine.state()["result"])
        machine.tick()
        self.assert_untouched()
        machine.service = (0, IDLE)
        machine.tick()
        self.assert_untouched(320)
        state = machine.state()
        self.assertEqual((state["staged"], state["previous"], state["transaction"]), (None, {"version": 319}, None))
        self.assertEqual(version_of(machine.updates / "previous" / contract.APP), 319)
        self.assertEqual(machine.answers, [])

    def test_unknown_or_busy_process_state_fails_closed(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        cases = [
            ("service", (0, "unexpected output\n")),
            ("service", (1, "")),
            ("service", (0, RUNNING)),
            ("service", (0, "\tstate = not running\n\tpid = abc\n")),
            ("service", (0, "\tactive count = 0\n\tstate = running\n\tpid = 99\n")),
            ("service", (0, "\tactive count = 0\n\tstate = spawn scheduled\n")),
            ("service", (0, "\tactive count = 2\n\tstate = not running\n")),
            ("process", None),
            ("lookup", None),
        ]
        for kind, value in cases:
            with self.subTest(kind=kind, value=value):
                machine.service = value if kind == "service" else (113, "")
                updater = machine.updater()
                if kind == "process":
                    machine.processes[20] = None
                    machine.launch(20, machine.target)
                if kind == "lookup":
                    machine.processes[21] = (0, 0)
                    updater.path_of = mock.Mock(side_effect=contract.Refusal("lookup denied"))
                with mock.patch("builtins.print"):
                    code = updater.command_install(None)
                self.assertEqual(code, 0)
                self.assertEqual(machine.state()["decision"], "install")
                self.assertIsNone(machine.state()["transaction"])
                machine.processes.clear()
                self.assert_untouched()

    def test_unresolved_executables_fall_back_to_a_strict_process_listing(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        listing = {}
        executable = str(machine.target / contract.EXECUTABLE)

        def ps(argv, timeout=900, env=None, cwd=None):
            machine.calls.append(list(argv))
            self.assertEqual(argv[:5], ["/bin/ps", "-ww", "-o", "comm=", "-p"])
            return completed(argv, *listing[int(argv[5])])

        def updater():
            result = machine.updater()
            result.path_of = lambda pid: update.unresolved_path(pid, errno.ENOENT, ps)
            return result

        def processes():
            with mock.patch("builtins.print") as printed:
                self.assertEqual(updater().command_status(None), 0)
            return printed.call_args[0][0].splitlines()[-1]

        def install_waits():
            with mock.patch("builtins.print"):
                self.assertEqual(updater().command_install(None), 0)
            self.assertIn("waits", machine.state()["result"])
            self.assertEqual(machine.state()["decision"], "install")
            self.assert_untouched()

        for code in (errno.EPERM, errno.EACCES, errno.EINVAL):
            with self.subTest(code=code), self.assertRaises(contract.Refusal):
                update.unresolved_path(80, code, ps)
        self.assertIsNone(update.unresolved_path(80, errno.ESRCH, ps))
        self.assertFalse(any(call[0] == "/bin/ps" for call in machine.calls))
        machine.processes = {70: None}
        unknown = [
            (0, "CoreAISamples\n"), (0, "CoreAISamples --local-tools-service\n"), (0, "/opt/one\n/opt/two\n"),
            (0, ""), (0, "\n"), (0, "<defunct>\n"), (0, " /opt/tool\n"), (0, "/opt/../tool\n"), (0, "/\n"),
            (1, ""), (1, executable + "\n"),
        ]
        for result in unknown:
            with self.subTest(result=result):
                listing[70] = result
                self.assertTrue(processes().startswith("processes: unknown ("))
                install_waits()
        listing[70] = (0, executable + "\n")
        self.assertEqual(processes(), "processes: app running; integration service idle (launchctl state: not loaded)")
        install_waits()
        listing[70] = (0, str(machine.updates / "staged" / contract.APP / contract.EXECUTABLE) + "\n")
        install_waits()
        machine.processes = {4242: None}
        listing[4242] = (0, executable + "\n")
        machine.service = (0, RUNNING)
        self.assertEqual(processes(), "processes: app not running; integration service busy (launchctl state: running)")
        install_waits()
        machine.service = (113, "")
        machine.processes = {70: None, 71: None}
        listing[70] = (0, "/opt/fixture/bin/replaced tool\n")
        listing[71] = (0, str(machine.root / "elsewhere/bin/deleted helper"))
        self.assertEqual(processes(), "processes: app not running; integration service idle (launchctl state: not loaded)")
        with mock.patch("builtins.print"):
            self.assertEqual(updater().command_install(None), 0)
        self.assert_untouched(320)

    def test_launch_during_the_fence_aborts_and_restores_the_executable(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        fenced = []

        def settle():
            fenced.append(stat.S_IMODE(os.stat(machine.target / contract.EXECUTABLE).st_mode))
            machine.launch(30, machine.target)

        machine.during_settle = settle
        with mock.patch.object(update, "swap", side_effect=AssertionError("swapped")) as swapped:
            machine.approve()
        swapped.assert_not_called()
        self.assertEqual(fenced, [0o644])
        state = machine.state()
        self.assertEqual((state["decision"], state["transaction"]), ("install", None))
        self.assertIn("waits", state["result"])
        self.assertEqual(version_of(machine.updates / "staged" / contract.APP), 320)
        self.assert_untouched()

    def test_process_from_the_previous_version_after_the_swap_rolls_back(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        real_swap = update.swap
        swaps = []

        def racing_swap(first, second):
            real_swap(first, second)
            swaps.append(first)
            if len(swaps) == 1:
                machine.launch(40, Path(second).parent)

        with mock.patch.object(update, "swap", racing_swap):
            machine.approve()
        self.assertEqual(len(swaps), 2)
        del machine.processes[40]
        self.assertEqual(version_of(machine.updates / "staged" / contract.APP), 320)
        self.assertEqual(stat.S_IMODE(os.stat(machine.updates / "staged" / contract.APP / contract.EXECUTABLE).st_mode), 0o755)
        self.assertIsNone(machine.state()["transaction"])
        self.assert_untouched()

    def test_failed_swap_keeps_the_original_app_models_and_settings(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        with mock.patch.object(update, "swap", side_effect=OSError(errno.EPERM, "Operation not permitted")):
            machine.approve()
        state = machine.state()
        self.assertIn("Operation not permitted", state["result"])
        self.assertEqual((state["transaction"], state["staged"]["version"], state["decision"]), (None, 320, None))
        self.assertEqual(stat.S_IMODE(os.stat(machine.target / contract.EXECUTABLE).st_mode), 0o755)
        with mock.patch.object(update, "swap", side_effect=AssertionError("retried without a new approval")):
            machine.tick()
        self.assertEqual(machine.state()["staged"]["version"], 320)
        self.assert_untouched()

    def test_interrupted_update_is_recovered_from_the_journal(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        staged = machine.updates / "staged" / contract.APP
        state = machine.state()
        transaction = {"kind": "install", "phase": "fenced", "mode": 0o755, "candidate": str(staged), "from": 319, "to": 320}
        contract.write_json(machine.home / contract.SUPPORT / "updater/state.json", dict(state, gui=False, transaction=transaction))
        os.chmod(machine.target / contract.EXECUTABLE, 0o644)
        machine.tick()
        self.assertIsNone(machine.state()["transaction"])
        self.assert_untouched()
        update.swap(machine.target / "Contents", staged / "Contents")
        os.chmod(staged / contract.EXECUTABLE, 0o644)
        contract.write_json(machine.home / contract.SUPPORT / "updater/state.json", dict(machine.state(), transaction=dict(transaction, phase="swapped")))
        machine.tick()
        state = machine.state()
        self.assertEqual((state["transaction"], state["staged"], state["previous"]), (None, None, {"version": 319}))
        self.assertEqual(stat.S_IMODE(os.stat(machine.updates / "previous" / contract.APP / contract.EXECUTABLE).st_mode), 0o755)
        self.assert_untouched(320)

    def test_replayed_journal_after_the_renames_keeps_the_only_previous_copy(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        remembered = machine.state()
        machine.approve()
        transaction = {
            "kind": "install", "phase": "swapped", "mode": 0o755, "candidate": str(machine.updates / "staged" / contract.APP),
            "from": 319, "to": 320,
        }
        machine.journal(dict(remembered, transaction=transaction))
        for _ in range(3):
            machine.tick()
        self.assertIn("installed version 320; version 319 is kept for restore", machine.state()["result"])
        self.assert_kept(320, 319)
        with mock.patch("builtins.print"):
            self.assertEqual(machine.updater().command_restore(None), 0)
        self.assert_untouched(319)
        self.assertEqual(machine.layout(), {"staged": None, "previous": 320, "retired": None})

    def test_second_update_finishes_after_a_crash_at_any_step(self):
        for count in range(20):
            machine = self.fresh()
            machine.configure()
            machine.stage()
            machine.approve()
            machine.clock += update.CHECK_SPACING
            machine.stage(321)
            self.assertEqual(machine.layout(), {"staged": 321, "previous": 319, "retired": None})
            with self.crash_after(count) as events:
                try:
                    machine.approve()
                    crashed = False
                except Crash:
                    crashed = True
            with self.subTest(count=count, events=events):
                machine.tick()
                machine.tick()
                self.assert_kept(321, 320)
            if not crashed:
                break
        self.assertEqual(events, ["swap", "save", "rename", "rename", "rmtree", "save", "save"])
        self.assertEqual(count, len(events))

    def test_failed_journal_writes_keep_the_original_or_finish_on_the_next_run(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        write = contract.write_json

        def failing(journal):
            def fake(path, data, mode=0o600):
                if (data.get("transaction") is not None) == journal:
                    raise OSError(errno.ENOSPC, "No space left on device")
                return write(path, data, mode)
            return mock.patch.object(contract, "write_json", fake)

        with failing(True), mock.patch.object(update, "swap", side_effect=AssertionError("swapped")):
            machine.approve()
        state = machine.state()
        self.assertEqual((state["transaction"], state["staged"]["version"], state["decision"]), (None, 320, None))
        self.assertIn("No space left on device; it is offered again after the next quit", state["result"])
        self.assertEqual(machine.layout(), {"staged": 320, "previous": None, "retired": None})
        self.assert_untouched()
        with failing(False), mock.patch("builtins.print"):
            self.assertEqual(machine.updater().command_install(None), 1)
        state = machine.state()
        self.assertEqual((state["transaction"]["to"], state["staged"]["version"]), (320, 320))
        self.assertIn("No space left on device; it is retried at the next run", state["result"])
        self.assertEqual(machine.layout(), {"staged": None, "previous": 319, "retired": None})
        machine.tick()
        self.assert_kept(320, 319)

    def test_rotation_errors_never_discard_the_kept_copy(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        rename = os.rename

        def denied(source, destination):
            if Path(destination) == machine.updates / "previous":
                raise OSError(errno.EPERM, "Operation not permitted")
            return rename(source, destination)

        with mock.patch.object(os, "rename", denied):
            machine.approve()
            for _ in range(2):
                machine.clock += update.CHECK_SPACING
                machine.launch(12, machine.target)
                machine.tick()
                del machine.processes[12]
                machine.tick()
            with mock.patch("builtins.print"):
                self.assertEqual(machine.updater().command_check(None), 1)
        state = machine.state()
        self.assertEqual((state["transaction"]["to"], state["staged"]["version"]), (320, 320))
        self.assertIn("Operation not permitted; it is retried at the next run", state["result"])
        self.assertEqual(machine.layout(), {"staged": 319, "previous": None, "retired": None})
        self.assertEqual(machine.mode(machine.updates / "staged" / contract.APP), 0o755)
        machine.tick()
        self.assert_kept(320, 319)

    def test_unrecognized_journals_change_nothing(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        state = dict(machine.state(), gui=False)
        staged = machine.updates / "staged" / contract.APP
        elsewhere = machine.root / "elsewhere" / contract.APP
        make_app(elsewhere, 318)
        for app in (machine.target, elsewhere):
            os.chmod(app / contract.EXECUTABLE, 0o644)
        good = {"kind": "install", "phase": "fenced", "mode": 0o755, "candidate": str(staged), "from": 319, "to": 320}
        journals = [
            dict(good, candidate=str(elsewhere)), dict(good, candidate=str(machine.updates / "previous" / contract.APP)),
            dict(good, candidate=None), dict(good, kind="restore"), dict(good, kind="migrate"), dict(good, phase="renamed"),
            dict(good, mode=0o644), dict(good, mode="0755"), dict(good, mode=0o100755), dict(good, to=True), dict(good, to=319),
            {key: value for key, value in good.items() if key != "from"}, "install", [good],
        ]
        for index, journal in enumerate(journals):
            with self.subTest(index=index):
                machine.journal(dict(state, transaction=journal))
                machine.tick()
                with mock.patch("builtins.print") as printed:
                    self.assertEqual(machine.updater().command_install(None), 1)
                    self.assertEqual(machine.updater().command_restore(None), 1)
                self.assertIn("the update journal is not recognized, so nothing was changed", printed.call_args[0][0])
                self.assertEqual(machine.state()["transaction"], journal)
                self.assertEqual([machine.mode(machine.target), machine.mode(elsewhere), machine.mode(staged)], [0o644, 0o644, 0o755])
                self.assertEqual(machine.layout(), {"staged": 320, "previous": None, "retired": None})
        machine.journal(dict(state, transaction=good))
        machine.tick()
        self.assertIsNone(machine.state()["transaction"])
        self.assertEqual(machine.mode(elsewhere), 0o644)
        self.assert_untouched()

    def test_unexpected_update_folders_stop_without_moving_or_deleting_copies(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        remembered = machine.state()
        machine.approve()
        staged, previous, retired = (machine.updates / name for name in ("staged", "previous", "retired"))
        transaction = {
            "kind": "install", "phase": "swapped", "mode": 0o755, "candidate": str(staged / contract.APP), "from": 319, "to": 320,
        }

        def stopped(expected):
            machine.journal(dict(remembered, transaction=transaction))
            machine.tick()
            machine.tick()
            with mock.patch("builtins.print") as printed:
                self.assertEqual(machine.updater().command_install(None), 1)
            self.assertIn("does not hold version 319 where the update journal expects it, so nothing was moved", printed.call_args[0][0])
            self.assertEqual(machine.state()["transaction"], transaction)
            self.assertEqual(machine.layout(), expected)
            self.assert_untouched(320)

        os.rename(previous, retired)
        stopped({"staged": None, "previous": None, "retired": 319})
        os.rename(retired, previous)
        make_app(staged / contract.APP, 318)
        stopped({"staged": 318, "previous": 319, "retired": None})
        shutil.rmtree(staged)
        staged.symlink_to(previous)
        stopped({"staged": 319, "previous": 319, "retired": None})
        staged.unlink()
        retired.write_text("")
        stopped({"staged": None, "previous": 319, "retired": None})
        retired.unlink()
        machine.tick()
        self.assert_kept(320, 319)

    def test_newer_installed_app_is_never_downgraded(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        shutil.rmtree(machine.target)
        make_app(machine.target, 321)
        with mock.patch("builtins.print"):
            self.assertEqual(machine.updater().command_install(None), 1)
        self.assertIn("is not newer than the installed version 321", machine.state()["result"])
        self.assert_untouched(321)

    def test_installed_app_from_another_team_is_never_replaced(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        (machine.target / "Contents/_CodeSignature/team").write_text(OTHER_TEAM)
        with mock.patch("builtins.print"):
            self.assertEqual(machine.updater().command_install(None), 1)
        self.assertIn("installed app signature check failed", machine.state()["result"])
        self.assertIsNone(machine.state()["staged"])
        self.assert_untouched()

    def test_restore_brings_back_the_previous_version_and_skips_the_newer_one(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        machine.approve()
        self.assert_untouched(320)
        machine.launch(50, machine.target)
        with mock.patch("builtins.print"):
            self.assertEqual(machine.updater().command_restore(None), 1)
        self.assert_untouched(320)
        del machine.processes[50]
        with mock.patch("builtins.print"):
            self.assertEqual(machine.updater().command_restore(None), 0)
        self.assert_untouched(319)
        state = machine.state()
        self.assertEqual((state["skip"], state["previous"]), (320, {"version": 320}))
        machine.clock += update.CHECK_SPACING
        machine.launch(51, machine.target)
        machine.tick()
        self.assertIsNone(machine.state()["staged"])
        self.assertIn("up to date", machine.state()["result"])

    def test_lock_and_hold_prevent_installation(self):
        machine = self.machine
        machine.configure()
        machine.stage()
        with contract.locked(machine.home / contract.SUPPORT / "updater/lock"):
            with self.assertRaises(contract.Busy):
                machine.updater().command_install(None)
        with mock.patch("builtins.print"):
            machine.updater().command_hold(None)
            self.assertEqual(machine.updater().command_install(None), 1)
        machine.launch(60, machine.target)
        machine.tick()
        del machine.processes[60]
        machine.tick()
        self.assert_untouched()
        with mock.patch("builtins.print"):
            machine.updater().command_resume(None)
            self.assertEqual(machine.updater().command_install(None), 0)
        self.assert_untouched(320)

    def test_failures_are_logged_without_private_values(self):
        machine = self.machine
        machine.configure()
        machine.releases.append({"tag_name": "mac-320", "draft": False, "prerelease": False})
        machine.launch(10, machine.target)
        machine.tick()
        log = machine.out.getvalue()
        self.assertEqual(contract.redact(str(Path.home()) + "/Library " + TEAM, [TEAM]), "~/Library [private]")
        self.assertIn("[private]", log)
        self.assertNotIn("fixture-releases", log)
        machine.destination["private"] = False
        machine.clock += update.CHECK_SPACING
        del machine.processes[10]
        machine.tick()
        machine.launch(10, machine.target)
        machine.tick()
        self.assertIn("not the approved private repository", machine.state()["result"])
        self.assertIsNone(machine.state()["staged"])
        self.assert_untouched()

    def test_setup_installs_an_isolated_agent(self):
        machine = self.machine
        arguments = argparse.Namespace(
            release_repo=REPOSITORY, release_repo_id=REPOSITORY_ID, team_id=TEAM, gh=str(machine.gh), interval=60, no_load=False)
        with mock.patch("builtins.print") as printed:
            self.assertEqual(machine.updater().command_setup(arguments), 0)
        agent = plistlib.loads((machine.home / "Library/LaunchAgents" / (update.LABEL + ".plist")).read_bytes())
        binary = machine.home / contract.SUPPORT / "updater/bin"
        self.assertEqual(agent["ProgramArguments"], ["/usr/bin/python3", "-I", "-B", str(binary / "update.py"), "tick"])
        self.assertEqual((agent["StartInterval"], agent["LimitLoadToSessionType"]), (60, "Aqua"))
        for name in ("contract.py", "update.py"):
            self.assertEqual((binary / name).read_bytes(), (HERE / name).read_bytes())
        self.assertEqual(stat.S_IMODE(os.stat(machine.home / contract.SUPPORT / "updater/config.json").st_mode), 0o600)
        self.assertEqual([call[:2] for call in machine.calls if call[0] == "/bin/launchctl"], [["/bin/launchctl", "print"], ["/bin/launchctl", "bootstrap"]])
        self.assertNotIn("fixture-releases", str(printed.call_args_list))
        self.assert_untouched()

    def test_system_calls_for_processes_and_swaps(self):
        self.assertIn(os.getpid(), update.user_pids())
        self.assertTrue(os.path.isabs(update.pid_path(os.getpid())))
        self.assertIsNone(update.pid_path(999999))
        first, second = self.machine.root / "first", self.machine.root / "second"
        first.mkdir()
        second.mkdir()
        (first / "name").write_text("first")
        (second / "name").write_text("second")
        update.swap(first, second)
        self.assertEqual(((first / "name").read_text(), (second / "name").read_text()), ("second", "first"))


if __name__ == "__main__":
    unittest.main()
