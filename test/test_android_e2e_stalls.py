#!/usr/bin/env python3
"""Deviceless checks for the e2e helper's adb bounds and stall evidence.

No phone, no emulator and no real adb: a fake adb on PATH answers the device
table, shell commands and installs, blocks where a test asks it to, and records
every call.  A tiny screenstream_client module stands in for the PyPI package,
so a normal run can reach its recording checks without downloading anything.

The three cases are the ones in issue #36: a blocked install fails within its
bound and leaves screen.png/ui.xml/window.txt, a Play Protect dump gets the
"Don't send" tap by its text and exactly one install retry, and a normal run
still installs both APKs once and records the screenstream run as before.
The recording nudge cases run in-process against a synthetic screenstream
client, with a short patched RECORD_BASE_NUDGE_S.
"""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
E2E = ROOT / "test" / "android-e2e.py"

FAKE_ADB = """#!/bin/sh
# Everything is recorded before the command is interpreted, so a test can
# assert the order of the install, the tap and the retried install.
state=${FAKE_ADB_STATE:?}
printf '%s\\n' "$*" >>"$state/calls"

[ "$1" = "-s" ] && shift 2
command=$1
shift || true

case "$command" in
  devices)
    printf 'List of devices attached\\n%s\\tdevice\\n' "${FAKE_ADB_SERIAL:-FAKE123}"
    ;;
  install)
    count=$(cat "$state/install_count" 2>/dev/null || echo 0)
    count=$((count + 1))
    printf '%s\\n' "$count" >"$state/install_count"
    if [ "${FAKE_INSTALL:-ok}" = block ]; then
      exec sleep 600
    fi
    if [ "${FAKE_INSTALL:-ok}" = block-once ] && [ "$count" = 1 ]; then
      exec sleep 600
    fi
    echo "Success"
    ;;
  shell)
    line=$1
    case "$line" in
      "pm list packages com.termux")
        echo "package:com.termux"
        ;;
      "dumpsys window")
        cat "$state/window.txt"
        ;;
      "uiautomator dump "*)
        remote=${line#uiautomator dump }
        cp "$state/ui.xml" "$state/$(basename "$remote")"
        echo "UI hierchary dumped to: $remote"
        ;;
      "input tap "*)
        printf '%s\\n' "$line" >>"$state/taps"
        echo "$line"
        ;;
      "cat "*)
        cat "$state/marks.tsv"
        ;;
      "am instrument "*)
        count=$(cat "$state/instrument_count" 2>/dev/null || echo 0)
        count=$((count + 1))
        printf '%s\\n' "$count" >"$state/instrument_count"
        if [ "$count" = 1 ]; then
          echo "OK (3 tests)"
        else
          echo "OK (1 tests)"
        fi
        ;;
      *)
        :
        ;;
    esac
    ;;
  pull)
    remote=$1
    destination=$2
    cp "$state/$(basename "$remote")" "$destination" || exit 1
    ;;
  exec-out)
    # screencap -p: the bytes are not decoded by the helper, only kept.
    printf 'fakepng\\n'
    ;;
  *)
    echo "fake adb: unsupported: $*" >&2
    exit 1
    ;;
esac
"""

LAUNCHER_UI = """<?xml version="1.0" encoding="UTF-8" standalone="yes" ?>
<hierarchy rotation="0">
  <node index="0" text="Launcher" package="com.android.launcher3" bounds="[0,0][1440,2560]" />
</hierarchy>
"""

PLAY_PROTECT_UI = """<?xml version="1.0" encoding="UTF-8" standalone="yes" ?>
<hierarchy rotation="0">
  <node index="0" text="Google Play Protect" package="com.android.vending" bounds="[80,1000][1360,1120]" />
  <node index="1" text="Send app for a security check?" package="com.android.vending" bounds="[80,1320][1360,1440]" />
  <node index="2" text="Screen stream is unknown to Play Protect." package="com.android.vending" bounds="[80,1500][1360,1800]" />
  <node index="3" text="Don't send" resource-id="android:id/button2" class="android.widget.Button" package="com.android.vending" bounds="[64,2400][656,2528]" />
</hierarchy>
"""

LAUNCHER_WINDOW = (
    "mCurrentFocus=Window{abc u0 com.android.launcher3/.Launcher}\n"
    "mFocusedApp=ActivityRecord{def u0 com.android.launcher3/.Launcher}\n"
)

PLAY_PROTECT_WINDOW = (
    "mCurrentFocus=Window{abc u0 com.android.vending/"
    "com.google.android.finsky.installqueue.InstallQueueActivity}\n"
)

MARKS = (
    "start\tio.github.mbanucu.freebuffnative.SetupFlowTest"
    "#aHomeShowsPreflightStatusAndActions\t1000000100\t\t\n"
    "start\tio.github.mbanucu.freebuffnative.SetupFlowTest"
    "#bConsentShowsTheDownloadSourcesAndCommand\t1000000200\t\t\n"
    "start\tio.github.mbanucu.freebuffnative.SetupFlowTest"
    "#cCheckRendersTheStatusCard\t1000000300\t\t\n"
    "start\tio.github.mbanucu.freebuffnative.DeniedPermissionTest"
    "#asksForThePermissionAndKeepsTheDenialHonest\t1000000400\t\t\n"
)

FAKE_SCREENSTREAM = '''"""The two members test/android-e2e.py uses from screenstream_client."""

import json
import os
from pathlib import Path


class Run:
    def __init__(self, *, out, serial=None, apk=None, version=None,
                 sha256=None, record=True, ui_record=True, **_extra):
        self.out = Path(out)
        self.serial = serial
        self.apk = Path(apk) if apk is not None else None
        self.version = version
        self.sha256 = sha256
        self.record = record
        self.ui_record = ui_record

    def start(self):
        self.out.mkdir(parents=True, exist_ok=True)
        (self.out / "screen.mp4").write_bytes(b"mp4\\n")
        (self.out / "index.csv").write_text("n,device_ns\\n", encoding="utf-8")
        (self.out / "run.json").write_text(json.dumps({
            "source": "screenstream",
            "recording_from_ns": 1000000000,
            "artifacts": {"ui": {"index": "index.csv"}},
        }), encoding="utf-8")
        state = Path(os.environ["FAKE_ADB_STATE"])
        (state / "screenstream_start").write_text(json.dumps({
            "version": self.version,
            "apk": str(self.apk),
            "sha256": self.sha256,
            "serial": self.serial,
        }), encoding="utf-8")

    def mark_frame(self, mark):
        name = mark["name"].replace("#", "_")
        frame = self.out / "frames" / (name + ".png")
        frame.parent.mkdir(parents=True, exist_ok=True)
        frame.write_bytes(b"png\\n")
        return frame

    def stop(self):
        state = Path(os.environ["FAKE_ADB_STATE"])
        (state / "screenstream_stop").write_text("stopped\\n", encoding="utf-8")
'''


def write_executable(path, text):
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def write_state(state, ui=LAUNCHER_UI, window=LAUNCHER_WINDOW):
    state.mkdir(parents=True, exist_ok=True)
    (state / "ui.xml").write_text(ui, encoding="utf-8")
    (state / "window.txt").write_text(window, encoding="utf-8")
    (state / "marks.tsv").write_text(MARKS, encoding="utf-8")


def fake_tools(directory, install="ok", ui=LAUNCHER_UI, window=LAUNCHER_WINDOW):
    """A PATH with a fake adb, and a fake screenstream client on PYTHONPATH."""
    directory = Path(directory)
    bin_dir = directory / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    write_executable(bin_dir / "adb", FAKE_ADB)
    state = directory / "state"
    write_state(state, ui=ui, window=window)

    pymods = directory / "pymods"
    package = pymods / "screenstream_client"
    package.mkdir(parents=True, exist_ok=True)
    (package / "__init__.py").write_text("", encoding="utf-8")
    (package / "run.py").write_text(FAKE_SCREENSTREAM, encoding="utf-8")

    env = os.environ.copy()
    env["PATH"] = str(bin_dir) + os.pathsep + env.get("PATH", "")
    env["PYTHONPATH"] = str(pymods) + (
        os.pathsep + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
    env["FAKE_ADB_STATE"] = str(state)
    env["FAKE_ADB_SERIAL"] = "FAKE123"
    env["FAKE_INSTALL"] = install
    return env, state


def make_apks(directory):
    directory = Path(directory)
    apk = directory / "app-debug.apk"
    test_apk = directory / "app-debug-androidTest.apk"
    screenstream_apk = directory / "screenstream-0.6.2.apk"
    apk.write_bytes(b"apk\n")
    test_apk.write_bytes(b"test-apk\n")
    screenstream_apk.write_bytes(b"screenstream-apk\n")
    return apk, test_apk, screenstream_apk


def run_e2e(args, env, timeout=60):
    return subprocess.run([sys.executable, str(E2E), *args], cwd=ROOT, env=env,
                          capture_output=True, text=True, timeout=timeout)


class InstallStallTests(unittest.TestCase):
    def test_a_blocked_install_fails_within_its_bound_and_writes_the_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            env, state = fake_tools(directory, install="block")
            apk, test_apk, screenstream_apk = make_apks(directory)
            run_dir = Path(directory) / "run"
            started = time.monotonic()
            done = run_e2e([
                "--apk", str(apk), "--test-apk", str(test_apk),
                "--screenstream-apk", str(screenstream_apk),
                "--run-dir", str(run_dir), "--serial", "FAKE123",
                "--install-timeout", "1",
            ], env)
            elapsed = time.monotonic() - started

            self.assertEqual(1, done.returncode, done.stderr)
            # The bound is 1 s.  Thirty seconds leaves room for a slow CI host
            # and still proves the run did not wait for the default 300 s
            # bound.
            self.assertLess(elapsed, 30)
            self.assertIn("timed out after 1s", done.stdout)
            self.assertIn("focused window", done.stdout)
            self.assertIn("com.android.launcher3", done.stdout)
            self.assertIn("dialog text", done.stdout)
            self.assertIn("Launcher", done.stdout)
            for name in ("screen.png", "ui.xml", "window.txt"):
                path = run_dir / name
                self.assertTrue(path.is_file(), name)
                self.assertGreater(path.stat().st_size, 0, name)
            self.assertIn("<hierarchy", (run_dir / "ui.xml").read_text(
                encoding="utf-8"))
            self.assertIn("mCurrentFocus=", (run_dir / "window.txt").read_text(
                encoding="utf-8"))
            calls = (state / "calls").read_text(encoding="utf-8")
            self.assertIn("exec-out screencap -p", calls)
            self.assertIn("shell dumpsys window", calls)
            self.assertIn("shell uiautomator dump", calls)
            self.assertIn(" pull ", calls)
            self.assertEqual("1", (state / "install_count").read_text(
                encoding="utf-8").strip())
            self.assertFalse((state / "taps").exists())

    def test_play_protect_is_tapped_by_text_and_the_install_retried_once(self):
        with tempfile.TemporaryDirectory() as directory:
            env, state = fake_tools(directory, install="block-once",
                                    ui=PLAY_PROTECT_UI,
                                    window=PLAY_PROTECT_WINDOW)
            apk, _test_apk, _screenstream_apk = make_apks(directory)
            run_dir = Path(directory) / "run"
            with mock.patch.dict(os.environ, env, clear=True):
                module = load_module()
                device = module.Device("FAKE123", run_dir=run_dir,
                                       install_timeout=1)
                output = device.install(apk, "io.github.mbanucu.freebuffnative")

            self.assertIn("Success", output)
            calls = (state / "calls").read_text(encoding="utf-8").splitlines()
            installs = [index for index, line in enumerate(calls)
                        if " install -r " in line]
            taps = [index for index, line in enumerate(calls)
                    if " shell input tap " in line]
            self.assertEqual(2, len(installs), calls)
            self.assertEqual(1, len(taps), calls)
            self.assertLess(installs[0], taps[0])
            self.assertLess(taps[0], installs[1])
            # The selector is the "Don't send" node's own bounds: its text is
            # in the dump, not a constant coordinate in the helper.
            self.assertIn("shell input tap 360 2464", calls[taps[0]])
            self.assertEqual("2", (state / "install_count").read_text(
                encoding="utf-8").strip())
            for name in ("screen.png", "ui.xml", "window.txt"):
                self.assertTrue((run_dir / name).is_file(), name)
            self.assertIn("Send app for a security check?",
                          (run_dir / "ui.xml").read_text(encoding="utf-8"))

    def test_a_normal_run_installs_both_apks_once_and_records_the_run(self):
        with tempfile.TemporaryDirectory() as directory:
            env, state = fake_tools(directory)
            apk, test_apk, screenstream_apk = make_apks(directory)
            run_dir = Path(directory) / "run"
            done = run_e2e([
                "--apk", str(apk), "--test-apk", str(test_apk),
                "--screenstream-apk", str(screenstream_apk),
                "--run-dir", str(run_dir), "--serial", "FAKE123",
            ], env)

            self.assertEqual(0, done.returncode, done.stdout + done.stderr)
            calls = (state / "calls").read_text(encoding="utf-8").splitlines()
            installs = [line for line in calls if " install -r " in line]
            self.assertEqual(2, len(installs), calls)
            self.assertTrue(any(str(apk) in line for line in installs))
            self.assertTrue(any(str(test_apk) in line for line in installs))
            self.assertFalse((state / "taps").exists())
            self.assertEqual("2", (state / "instrument_count").read_text(
                encoding="utf-8").strip())

            started = json.loads((state / "screenstream_start").read_text(
                encoding="utf-8"))
            self.assertEqual("0.6.2", started["version"])
            self.assertEqual(str(screenstream_apk), started["apk"])
            self.assertEqual("7e579d9e6e14ba20e5ab898544121322529c95bf87b9eb1f74a2e9064e10f3f7",
                             started["sha256"])
            self.assertEqual("FAKE123", started["serial"])

            doc = json.loads((run_dir / "run.json").read_text(encoding="utf-8"))
            self.assertEqual("screenstream", doc["source"])
            self.assertEqual(4, len(doc["marks"]))
            self.assertEqual(4, len(doc["artifacts"]["frames"]))
            for name in ("screen.mp4", "run.json"):
                self.assertTrue((run_dir / name).is_file(), name)
            for name in doc["artifacts"]["frames"]:
                self.assertTrue((run_dir / name).is_file(), name)
            self.assertTrue((state / "screenstream_stop").is_file())


def load_module():
    spec = importlib.util.spec_from_file_location("android_e2e_stalls", E2E)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class RecordingNudgeTests(unittest.TestCase):
    """The base wait gets one benign key event, and only while it waits."""

    KEY = "input keyevent KEYCODE_VOLUME_UP"

    def invoke(self, record_start):
        """Run start_recording against a synthetic client and fake device.

        `record_start(run, device_error)` replaces the client's own method, so
        a case can sleep, return a base or raise the client's DeviceError.
        """
        module = load_module()
        shells = []

        class Device:
            serial = "FAKE123"

            def shell(self, command):
                shells.append(command)
                return ""

        class DeviceError(RuntimeError):
            pass

        class Run:
            def __init__(self, **_kwargs):
                pass

            def start(self):
                self.record_start()

            def record_start(self):
                return record_start(self, DeviceError)

        fake_run = types.ModuleType("screenstream_client.run")
        fake_run.Run = Run
        package = types.ModuleType("screenstream_client")
        package.__path__ = []

        with tempfile.TemporaryDirectory() as directory:
            apk = Path(directory) / "screenstream-0.6.2.apk"
            apk.write_bytes(b"apk\n")
            run_dir = Path(directory) / "run"
            with mock.patch.dict(sys.modules, {
                    "screenstream_client": package,
                    "screenstream_client.run": fake_run,
            }), mock.patch.object(module, "RECORD_BASE_NUDGE_S", 0.05):
                try:
                    result = module.start_recording(
                        Device(), run_dir, apk, "0.6.2", "sha")
                except Exception as error:
                    result = error
        return result, shells, DeviceError

    def test_a_still_screen_is_nudged_once_while_the_base_is_missing(self):
        def record_start(_run, _device_error):
            time.sleep(0.3)
            return 1000000000

        result, shells, _device_error = self.invoke(record_start)

        self.assertNotIsInstance(result, Exception)
        self.assertEqual([self.KEY], shells)

    def test_a_missing_base_keeps_the_clients_original_error(self):
        status = ("state=streaming\n"
                  "recording=/storage/emulated/0/Android/data/"
                  "io.github.mbanucu.screenstream.app/files/recordings/"
                  "screen-20261202-024030.mp4\n"
                  "recorded_frames=0\n"
                  "recording_from_ns=-\n"
                  "recording_from_ns_state=unknown")
        message = ("the recording has no recording_from_ns within 20.0 s: "
                   + status)

        def record_start(_run, device_error):
            time.sleep(0.3)
            raise device_error(message)

        result, shells, device_error = self.invoke(record_start)

        self.assertIsInstance(result, device_error)
        self.assertEqual(message, str(result))
        self.assertIn("state=streaming", str(result))
        self.assertIn("recording_from_ns=-", str(result))
        self.assertEqual([self.KEY], shells)

    def test_an_immediate_base_is_not_nudged(self):
        def record_start(_run, _device_error):
            return 1000000000

        result, shells, _device_error = self.invoke(record_start)
        # Stay past the patched 0.05 s nudge: a timer that was not cancelled
        # would have sent the key event by now.
        time.sleep(0.15)

        self.assertNotIsInstance(result, Exception)
        self.assertEqual([], shells)


if __name__ == "__main__":
    unittest.main()
