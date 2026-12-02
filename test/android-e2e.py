#!/usr/bin/env python3
"""Run the app's end-to-end test on a real device.

The test itself is an instrumentation test (android/app/src/androidTest): it does
the clicking through accessibility, waits on accessibility events, and asserts
what the app shows.  This script handles what has to happen outside the app
under test: install the APKs, start a screenstream recording, run
`am instrument`, and keep the MP4, the UI files and one frame per test in a
single run directory.

    python3 test/android-e2e.py [--apk PATH] [--test-apk PATH]
                                [--serial SERIAL] [--screenshots DIR]
                                [--run-dir DIR] [--screenstream-apk PATH]
                                [--screenstream-version VERSION]
                                [--screenstream-sha256 SHA256]
                                [--install-timeout SECONDS]
                                [--require-device] [--skip-native]

Every run records with screenstream.  The instrumentation writes a marker per
test through screenstream's `ui_marker` control call, so `run.json` maps
`SetupFlowTest#...` to a `device_ns` and a frame under `frames/`.  If that call
fails, the marker uses the test process's `SystemClock.elapsedRealtimeNanos()`
(the same clock as the frame sidecar) and `run.json` records the source as
`device_elapsed` instead of `ui_marker`; a raw reply or exception is kept in a
`diag` row and printed, so a failed marker names its cause.  The APK and its
SHA-256 are pinned to the screenstream 0.6.2 release; set SCREENSTREAM_APK (or
--screenstream-apk) to a downloaded copy.

Every adb call is bounded.  One install may legitimately take a couple of
minutes on the XPLORE 2, so it gets `INSTALL_TIMEOUT` (300 s); `am instrument`
runs a whole test class and gets `INSTRUMENT_TIMEOUT` (600 s); everything else
gets `ADB_TIMEOUT` (60 s).  When an install times out, `screen.png`, `ui.xml`
and `window.txt` are written into the run directory and the failure names the
focused window and the dialog text.  If the dump carries Play Protect's "Send
app for a security check?" prompt, the "Don't send" node is selected by its
text and tapped, and that install is retried once.  Evidence collection uses
`CAPTURE_TIMEOUT` (30 s) per command so a wedged adb cannot turn the artifacts
into a second wait.  `--install-timeout` lowers the install bound; the
deviceless tests use it to exercise a stall without waiting five minutes.

Exit codes: 0 pass, 1 failure, 77 skip (no adb, no device, no Termux, no APKs).
With --require-device a skip is reported as a failure instead of 77.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import threading
import time
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

PACKAGE = "io.github.mbanucu.freebuffnative"
TEST_PACKAGE = PACKAGE + ".test"
RUNNER = TEST_PACKAGE + "/" + PACKAGE + ".ScreenstreamTestRunner"
TEST_CLASS = PACKAGE + ".SetupFlowTest"
TERMINAL_CLASS = PACKAGE + ".TerminalPaneTest"
DENIED_CLASS = PACKAGE + ".DeniedPermissionTest"
# The tests that need no freebuff-native installation: the Overview and
# consent methods, the menu/About version page and the result-terminal class.
# They are the fallback when the native download does not fit the hosted job's
# budget; the native check is then a recorded follow-up, never a pass.
UI_ONLY_CLASSES = ",".join((
    TEST_CLASS + "#aHomeShowsPreflightStatusAndActions",
    TEST_CLASS + "#bConsentShowsTheDownloadSourcesAndCommand",
    TEST_CLASS + "#dMenuAndAboutShowThePackagedVersionAndRecipe",
    TERMINAL_CLASS,
))
REMOTE_FILES = "/sdcard/Android/data/" + PACKAGE + "/files"
REMOTE_SHOTS = REMOTE_FILES + "/screenshots"

# screenstream 0.6.2: the APK the run helper records with.  The release page
# carries the same value in screenstream-0.6.2.apk.sha256.  The Python helper
# defaults to the 0.4.0 pin, so both the version and the SHA are passed
# explicitly.
SCREENSTREAM_VERSION = "0.6.2"
SCREENSTREAM_SHA256 = "7e579d9e6e14ba20e5ab898544121322529c95bf87b9eb1f74a2e9064e10f3f7"
SCREENSTREAM_URL = ("https://github.com/MBanucu/screenstream/releases/download/"
                    "v%s/screenstream-%s.apk" %
                    (SCREENSTREAM_VERSION, SCREENSTREAM_VERSION))

# A debug install on the XPLORE 2 can take a couple of minutes; 300 s leaves
# room for a cold package manager without letting a Play Protect dialog hold
# the job until its own timeout.  A shell reply should take seconds, and even a
# logcat dump is far below 60 s.  `am instrument` is a separate case: it drives
# the whole test class and gets ten minutes.
INSTALL_TIMEOUT = 300.0
ADB_TIMEOUT = 60.0
INSTRUMENT_TIMEOUT = 600.0
# Evidence commands run after an install already timed out.  Each one is short
# so a wedged adbd cannot add another install-sized wait to the failure.
CAPTURE_TIMEOUT = 30.0
# A still screen can seed a recording with a frame a cold encoder drops, and
# then never produces another.  The helper nudges the screen once at this point
# of the client's own 20 s base wait; 5 s leaves the codec warm and the wait
# with plenty of room to observe the new frame.
RECORD_BASE_NUDGE_S = 5.0

PLAY_PROTECT_PACKAGE = "com.android.vending"
PLAY_PROTECT_PROMPT = "Send app for a security check?"
PLAY_PROTECT_DISMISS = "Don't send"
BOUNDS = re.compile(r"^\[(-?[0-9]+),(-?[0-9]+)\]\[(-?[0-9]+),(-?[0-9]+)\]$")
UI_DUMP_REMOTE = "/data/local/tmp/freebuff-native-e2e-ui.xml"


class Skip(Exception):
    pass


class CommandTimeout(RuntimeError):
    """An adb command did not finish before its bound."""


def say(message):
    print(message, flush=True)


def node_by_text(xml, label):
    """The first node whose text or content description is `label`.

    Play Protect renders "Don't send" with either an ASCII or a typographic
    apostrophe depending on the build, so both spellings select the same node.
    """
    try:
        root = ET.fromstring(xml or "")
    except ET.ParseError:
        return None
    wanted = label.replace("\u2019", "'")
    for node in root.iter("node"):
        for key in ("text", "content-desc"):
            value = (node.attrib.get(key) or "").strip()
            if value.replace("\u2019", "'") == wanted:
                return node
    return None


def node_centre(node):
    """The node's own centre, or None for malformed bounds."""
    match = BOUNDS.match((node.attrib.get("bounds") or "").strip())
    if match is None:
        return None
    x1, y1, x2, y2 = (int(value) for value in match.groups())
    if x2 <= x1 or y2 <= y1:
        return None
    return (x1 + x2) // 2, (y1 + y2) // 2


def dump_text(xml):
    """The first few text labels in a hierarchy, for an install failure."""
    try:
        root = ET.fromstring(xml or "")
    except ET.ParseError:
        return ""
    labels = []
    for node in root.iter("node"):
        for key in ("text", "content-desc"):
            value = (node.attrib.get(key) or "").strip()
            if value and value not in labels:
                labels.append(value)
        if len(labels) >= 8:
            break
    return " | ".join(labels)[:500]


def focused_window(dumpsys):
    """The focus line from `dumpsys window`, or "" when it has none."""
    for line in (dumpsys or "").splitlines():
        stripped = line.strip()
        for marker in ("mCurrentFocus=", "mFocusedWindow=", "mFocusedApp="):
            index = stripped.find(marker)
            if index < 0:
                continue
            value = stripped[index:]
            if value.endswith("null"):
                continue
            return value[:300]
    return ""


class StallScreen:
    """The screen, hierarchy and window collected after a stalled install."""

    def __init__(self, screen_path, ui_path, window_path, ui, window, problems):
        self.screen_path = screen_path
        self.ui_path = ui_path
        self.window_path = window_path
        self.ui = ui
        self.window = window
        self.problems = problems


class Device:
    def __init__(self, serial, run_dir=None, install_timeout=INSTALL_TIMEOUT):
        self.serial = serial
        self.run_dir = Path(run_dir) if run_dir is not None else None
        self.install_timeout = max(0.1, float(install_timeout))

    def adb(self, *args, binary=False, timeout=ADB_TIMEOUT):
        command = ["adb"] + (["-s", self.serial] if self.serial else []) + list(args)
        try:
            result = subprocess.run(command, capture_output=True, check=False,
                                    timeout=timeout)
        except FileNotFoundError:
            raise RuntimeError("adb is not installed") from None
        except subprocess.TimeoutExpired:
            raise CommandTimeout("adb " + " ".join(args) + " timed out after %gs"
                                 % timeout) from None
        if result.returncode != 0:
            raise RuntimeError("adb " + " ".join(args) + " failed: "
                               + result.stderr.decode("utf-8", "replace").strip())
        return result.stdout if binary else result.stdout.decode("utf-8", "replace")

    def shell(self, command, timeout=ADB_TIMEOUT):
        args = ["adb"] + (["-s", self.serial] if self.serial else []) + ["shell", command]
        try:
            result = subprocess.run(args, capture_output=True, check=False,
                                    timeout=timeout)
        except FileNotFoundError:
            raise RuntimeError("adb is not installed") from None
        except subprocess.TimeoutExpired:
            raise CommandTimeout("adb shell %s timed out after %gs"
                                 % (command, timeout)) from None
        return result.stdout.decode("utf-8", "replace")

    def capture_stall(self):
        """Write screen.png, ui.xml and window.txt into the run directory.

        Every command is bounded by CAPTURE_TIMEOUT; a failed capture is
        recorded in the files and in `problems` rather than hiding the install
        timeout that caused this collection.
        """
        if self.run_dir is None:
            raise RuntimeError("no run directory for the install evidence")
        self.run_dir.mkdir(parents=True, exist_ok=True)
        screen_path = self.run_dir / "screen.png"
        ui_path = self.run_dir / "ui.xml"
        window_path = self.run_dir / "window.txt"
        problems = []

        try:
            screen_path.write_bytes(self.adb("exec-out", "screencap", "-p",
                                             binary=True,
                                             timeout=CAPTURE_TIMEOUT))
        except RuntimeError as error:
            problems.append("screencap: " + str(error))

        window = ""
        try:
            window = self.shell("dumpsys window", timeout=CAPTURE_TIMEOUT)
        except RuntimeError as error:
            problems.append("dumpsys window: " + str(error))
        window_path.write_text(
            window + ("\n" if window and not window.endswith("\n") else ""),
            encoding="utf-8")

        dumped = ""
        try:
            dumped = self.shell("uiautomator dump " + UI_DUMP_REMOTE,
                                timeout=CAPTURE_TIMEOUT)
            self.adb("pull", UI_DUMP_REMOTE, str(ui_path),
                     timeout=CAPTURE_TIMEOUT)
        except RuntimeError as error:
            problems.append("uiautomator dump: " + str(error))
        try:
            ui = ui_path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            ui = ""
        if not ui and "<hierarchy" in dumped:
            # Some adb/device combinations answer on stdout instead of writing
            # the requested path; keep that hierarchy too.
            ui = dumped
        if not ui:
            ui = ("no uiautomator hierarchy was collected: "
                  + ("; ".join(problems) or "empty dump") + "\n")
        ui_path.write_text(ui, encoding="utf-8")
        return StallScreen(screen_path, ui_path, window_path, ui, window, problems)

    def tap_play_protect(self, screen):
        """Answer Play Protect by its text-addressed "Don't send" button.

        The label is the selector; the point is that node's own bounds, never a
        constant.  A layout change therefore moves the tap with the dialog
        instead of leaving a hard-coded coordinate behind.
        """
        if PLAY_PROTECT_PACKAGE not in screen.ui:
            return False
        if PLAY_PROTECT_PROMPT not in screen.ui:
            return False
        node = node_by_text(screen.ui, PLAY_PROTECT_DISMISS)
        point = node_centre(node) if node is not None else None
        if point is None:
            screen.problems.append(
                "the Play Protect prompt has no %r node with bounds"
                % PLAY_PROTECT_DISMISS)
            return False
        try:
            self.shell("input tap %d %d" % point, timeout=CAPTURE_TIMEOUT)
        except RuntimeError as error:
            screen.problems.append("input tap: " + str(error))
            return False
        return True

    def stall_message(self, args, screen):
        focus = focused_window(screen.window)
        dialog = dump_text(screen.ui)
        detail = (
            "adb %s timed out after %gs; focused window: %s; dialog text: %s; "
            "wrote %s, %s and %s"
            % (" ".join(args), self.install_timeout,
               focus or "none in dumpsys window",
               dialog or "none in uiautomator dump",
               screen.screen_path, screen.ui_path, screen.window_path))
        if screen.problems:
            detail += "; collection problems: " + "; ".join(screen.problems)
        return detail

    def install_once(self, path, replace=True):
        args = ["install"] + (["-r"] if replace else []) + [str(path)]
        try:
            return self.adb(*args, timeout=self.install_timeout)
        except CommandTimeout:
            screen = self.capture_stall()
            if not self.tap_play_protect(screen):
                raise RuntimeError(self.stall_message(args, screen)) from None
            say("  Play Protect prompt: tapped \"Don't send\", retrying once")
            try:
                return self.adb(*args, timeout=self.install_timeout)
            except CommandTimeout:
                screen = self.capture_stall()
            raise RuntimeError(self.stall_message(args, screen)) from None

    def install(self, path, package):
        say("  install " + path.name)
        try:
            return self.install_once(path)
        except RuntimeError as error:
            # Each CI build carries a new debug signature, so a build from
            # another run cannot be updated in place.
            if "INSTALL_FAILED_UPDATE_INCOMPATIBLE" not in str(error):
                raise
            self.shell("pm uninstall " + package)
            return self.install_once(path, replace=False)


def instrument(device, class_name, label=None, run_tag=None):
    """Run one test class; return (ok, output). The runner output is verbose."""
    name = label or class_name.rsplit(".", 1)[-1]
    extra = ""
    if run_tag:
        # The instrumentation reads this in ScreenstreamRule and writes its
        # marks to <external files>/screenstream-<tag>.tsv.  A tag per host run
        # keeps two runs on the same phone from mixing their marks.
        extra = " -e screenstreamRun " + run_tag
    out = device.shell("am instrument -w -r -e class '%s'%s %s"
                       % (class_name, extra, RUNNER),
                       timeout=INSTRUMENT_TIMEOUT)
    passed = re.search(r"OK \((\d+) tests?\)", out)
    if passed and "FAILURES!!!" not in out and "INSTRUMENTATION_FAILED" not in out:
        say("  %s: %s test(s) passed" % (name, passed.group(1)))
        return True, out
    say("  %s: failed" % name)
    # Print the whole runner output, not a filtered summary: this is what the
    # workflow uploads as instrumentation evidence when the job fails.
    say(out)
    return False, out


def test_count(output):
    """How many tests the runner says it executed, pass or fail."""
    match = re.search(r"OK \((\d+) tests?\)|Tests run: (\d+),", output)
    if not match:
        return 0
    return int(match.group(1) or match.group(2))


def adb_devices():
    try:
        out = subprocess.run(["adb", "devices"], capture_output=True,
                             text=True, check=False,
                             timeout=ADB_TIMEOUT).stdout
    except FileNotFoundError:
        raise Skip("adb is not installed")
    except subprocess.TimeoutExpired:
        raise Skip("adb devices timed out after %gs" % ADB_TIMEOUT)
    serials = []
    for line in out.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 2 and parts[1] == "device":
            serials.append(parts[0])
    return serials


def remote_marks(run_tag):
    return REMOTE_FILES + "/screenstream-" + run_tag + ".tsv"


def parse_marks(text):
    """Read the instrumentation's tab-separated marks.

    One line is `kind<TAB>Class#method<TAB>device_ns<TAB>n<TAB>revision<TAB>clock`.
    `clock` is `ui_marker` for a snapshot reply and `device_elapsed` when the
    control call failed and the test process's elapsed-realtime clock stood in.
    A `diag` row carries the raw reply or exception instead of a mark; it is
    read by parse_diagnostics and ignored here.  A line without a numeric
    device_ns is not a mark.
    """
    marks = []
    for line in text.splitlines():
        fields = line.rstrip("\r").split("\t")
        if len(fields) < 3:
            continue
        kind, name, raw_ns = fields[0], fields[1], fields[2]
        if kind not in ("start", "failed") or not name or not raw_ns.isdigit():
            continue
        clock = fields[5] if len(fields) > 5 else "ui_marker"
        if clock not in ("ui_marker", "device_elapsed"):
            clock = "ui_marker"
        mark = {"kind": kind, "name": name, "device_ns": int(raw_ns),
                "clock": clock}
        if len(fields) > 3 and fields[3].isdigit():
            mark["n"] = int(fields[3])
        if len(fields) > 4 and fields[4].isdigit():
            mark["revision"] = int(fields[4])
        marks.append(mark)
    return marks


def parse_diagnostics(text):
    """Read the raw replies/exceptions the instrumentation wrote beside marks.

    These are what turn "no marks" into a cause: `content` writes provider
    failures to stderr, and the mark bridge records them as `diag` rows.
    """
    diagnostics = []
    for line in text.splitlines():
        fields = line.rstrip("\r").split("\t")
        if len(fields) >= 3 and fields[0] == "diag" and fields[1]:
            diagnostics.append(fields[1] + ": " + fields[2])
    return diagnostics


def start_recording(device, run_dir, apk, version, sha256):
    """Install the pinned screenstream APK and start one recording.

    A still screen can leave the recorder without a base: screenstream seeds
    the encoder once, a cold encoder may drop that frame, and an unchanged
    screen never sends another.  While the client waits, one volume-key nudge
    is sent after RECORD_BASE_NUDGE_S so SystemUI draws a changed frame.  It
    shows the transient volume panel and leaves the disposable emulator's
    media volume one step higher.
    """
    try:
        from screenstream_client.run import Run
    except ImportError as error:
        raise RuntimeError(
            "screenstream-client is not installed; run `pip install "
            "screenstream-client==%s` (import failed: %s)" % (version, error))

    class NudgedRun(Run):
        """Move the picture if `record` is waiting for its first frame."""

        def record_start(self):
            nudge = threading.Timer(RECORD_BASE_NUDGE_S, self._show_a_frame)
            nudge.daemon = True
            nudge.start()
            try:
                return super().record_start()
            finally:
                nudge.cancel()

        def _show_a_frame(self):
            try:
                device.shell("input keyevent KEYCODE_VOLUME_UP")
            except Exception as error:  # a nudge must not mask the real error
                say("  recording nudge failed: %s" % error)

    if not apk.is_file():
        raise RuntimeError(
            "missing the screenstream APK %s; download screenstream-%s.apk "
            "from %s, set SCREENSTREAM_APK, or pass --screenstream-apk"
            % (apk, version, SCREENSTREAM_URL))

    run_dir.mkdir(parents=True, exist_ok=True)
    say("  screenstream %s recording %s" % (version, run_dir))
    run = NudgedRun(out=run_dir, serial=device.serial, apk=apk, version=version,
                    sha256=sha256, record=True, ui_record=True)
    run.start()
    return run


def attach_marks(run, entries):
    """Add the instrumentation's marks and one extracted frame per mark.

    A mark's `device_ns` is either the unchanged `ui_marker` reply or, when the
    control call failed, this process's elapsed-realtime time; both are the
    recording's clock, so its position in the MP4 is `device_ns -
    recording_from_ns`.  The mark's `clock` names the source, and the run-level
    `clock` summarises it (`mixed` if a run used both).  This function does not
    invent a timestamp.
    """
    doc_path = run.out / "run.json"
    if not doc_path.is_file():
        raise RuntimeError("no run.json in " + str(run.out))
    doc = json.loads(doc_path.read_text(encoding="utf-8"))
    base = doc.get("recording_from_ns")
    if not isinstance(base, int) or base <= 0:
        raise RuntimeError("run.json has no recording_from_ns; nothing was recorded")

    frames = []
    for entry in entries:
        name = entry["name"] + ("#failed" if entry["kind"] == "failed" else "")
        offset = entry["device_ns"] - base
        mark = {
            "name": name,
            "device_ns": entry["device_ns"],
            "clock": entry.get("clock", "ui_marker"),
            "offset_ns": offset,
            "offset_ms": offset / 1e6,
            "revision": entry.get("revision"),
            "n": entry.get("n"),
            "at": datetime.now(timezone.utc).isoformat(
                timespec="seconds").replace("+00:00", "Z"),
            "note": "instrumentation " + entry["kind"],
            "frame": None,
        }
        try:
            frame = run.mark_frame(mark)
        except Exception as error:  # FrameError, or a missing extractor
            mark["frame_error"] = str(error)
        else:
            mark["frame"] = str(frame.relative_to(run.out))
            frames.append(mark["frame"])
        doc.setdefault("marks", []).append(mark)

    clocks = {entry.get("clock", "ui_marker") for entry in entries}
    if clocks:
        doc["clock"] = next(iter(clocks)) if len(clocks) == 1 else "mixed"
    doc.setdefault("artifacts", {})["frames"] = frames
    doc_path.write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n",
                        encoding="utf-8")
    return doc


def verify_recording(run, doc):
    """Fail closed when the recording is not the evidence the issue asks for."""
    problems = []
    mp4 = run.out / "screen.mp4"
    if not mp4.is_file() or mp4.stat().st_size == 0:
        problems.append("missing screen.mp4")
    if doc.get("source") != "screenstream":
        problems.append("run.json source is %r, not 'screenstream'"
                        % doc.get("source"))
    if not isinstance(doc.get("recording_from_ns"), int) \
            or doc["recording_from_ns"] <= 0:
        problems.append("run.json has no recording_from_ns")
    ui = (doc.get("artifacts") or {}).get("ui") or {}
    if not any((run.out / name).is_file() for name in ui.values()):
        problems.append("no UI recording file (index.csv/events.ndjson) arrived")
    frames = (doc.get("artifacts") or {}).get("frames") or []
    if not frames:
        problems.append("no frames were extracted from the recording")
    elif not all((run.out / name).is_file() for name in frames):
        problems.append("a frame named in run.json is missing")
    missing = [mark.get("name", "?") for mark in doc.get("marks", [])
               if str(mark.get("note", "")).startswith("instrumentation")
               and not mark.get("frame")]
    if missing:
        problems.append("no frame for " + ", ".join(missing))
    if problems:
        raise RuntimeError("the screenstream run is incomplete: "
                           + "; ".join(problems))


def collect_screenshots(device, directory):
    """Copy the PNGs the tests wrote; --screenshots is the compatibility path."""
    shots = Path(directory)
    shots.mkdir(parents=True, exist_ok=True)
    for name in device.shell("ls " + REMOTE_SHOTS).split():
        if not name.endswith(".png"):
            continue
        data = device.adb("exec-out", "cat", REMOTE_SHOTS + "/" + name, binary=True)
        (shots / name).write_bytes(data)
        say("  shot " + str(shots / name))


def positive_seconds(value):
    try:
        seconds = float(value)
    except ValueError:
        raise argparse.ArgumentTypeError("not a number: %r" % value) from None
    if seconds <= 0:
        raise argparse.ArgumentTypeError("must be greater than zero")
    return seconds


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--apk", default="android/app/build/outputs/apk/debug/app-debug.apk")
    parser.add_argument("--test-apk",
                        default="android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk")
    parser.add_argument("--serial", default=None)
    parser.add_argument("--screenshots", default=None,
                        help="also copy the PNGs the tests wrote (fastlane)")
    parser.add_argument("--run-dir", default="out/android-e2e",
                        help="screenstream run directory (default: out/android-e2e)")
    parser.add_argument("--screenstream-apk", default=None,
                        help="screenstream APK (default: $SCREENSTREAM_APK or "
                             "out/screenstream-<version>.apk)")
    parser.add_argument("--screenstream-version", default=SCREENSTREAM_VERSION)
    parser.add_argument("--screenstream-sha256", default=SCREENSTREAM_SHA256)
    parser.add_argument("--install-timeout", type=positive_seconds,
                        default=INSTALL_TIMEOUT,
                        help="seconds to wait for one adb install "
                             "(default: %(default)g; a stalled install writes "
                             "screen.png, ui.xml and window.txt)")
    parser.add_argument("--require-device", action="store_true",
                        help="treat a skip (no device, Termux or APK) as a failure")
    parser.add_argument("--skip-native", action="store_true",
                        help="run only the native-free home, consent and result-"
                             "terminal tests; the native install check is then a "
                             "recorded follow-up")
    args = parser.parse_args()

    root = Path(__file__).resolve().parent.parent

    def resolve(value):
        path = Path(value)
        return path if path.is_absolute() else root / path

    apk = resolve(args.apk)
    test_apk = resolve(args.test_apk)
    run_dir = resolve(args.run_dir)
    screenstream_value = args.screenstream_apk or os.environ.get("SCREENSTREAM_APK")
    if screenstream_value:
        screenstream_apk = resolve(screenstream_value)
    else:
        screenstream_apk = root / "out" / ("screenstream-%s.apk"
                                          % args.screenstream_version)

    recorder = None
    recording_error = None
    try:
        serials = adb_devices()
        if not serials:
            raise Skip("no device: connect one with 'adb devices'")
        device = Device(args.serial or serials[0], run_dir=run_dir,
                        install_timeout=args.install_timeout)
        say("device " + device.serial)

        for path in (apk, test_apk):
            if not path.is_file():
                raise Skip("missing " + str(path) + " (build the debug and androidTest APKs)")
        if "package:com.termux" not in device.shell("pm list packages com.termux"):
            raise Skip("Termux is not installed on this device")

        say("install")
        device.install(apk, PACKAGE)
        device.install(test_apk, TEST_PACKAGE)
        device.shell("pm grant %s com.termux.permission.RUN_COMMAND" % PACKAGE)

        run_tag = time.strftime("%Y%m%d-%H%M%S") + "-" + str(os.getpid())
        marks_path = remote_marks(run_tag)
        device.shell("rm -f " + marks_path)

        recorder = start_recording(device, run_dir, screenstream_apk,
                                   args.screenstream_version,
                                   args.screenstream_sha256)
        ok_flow = False
        ok_denied = False
        expected_marks = 0
        try:
            say("instrument: setup flow"
                + (" (native-free tests only)" if args.skip_native else ""))
            ok_flow, flow_output = instrument(
                device,
                UI_ONLY_CLASSES if args.skip_native else TEST_CLASS + "," + TERMINAL_CLASS,
                "SetupFlowTest (Overview, consent and About) + TerminalPaneTest"
                if args.skip_native else None,
                run_tag=run_tag)
            expected_marks += test_count(flow_output)
            if args.skip_native:
                say("FOLLOW-UP: %s#cCheckRendersTheStatusCard was not run; "
                    "the native install check is not covered by this run" % TEST_CLASS)

            # Revoking a dangerous permission kills the app process, and the
            # runner lives there, so the denial path is a separate run with the
            # permission revoked before it starts.
            say("instrument: denied permission")
            device.shell("pm revoke %s com.termux.permission.RUN_COMMAND" % PACKAGE)
            ok_denied, denied_output = instrument(device, DENIED_CLASS,
                                                 run_tag=run_tag)
            expected_marks += test_count(denied_output)
            device.shell("pm grant %s com.termux.permission.RUN_COMMAND" % PACKAGE)
        finally:
            if args.screenshots:
                try:
                    collect_screenshots(device, args.screenshots)
                except Exception as error:
                    say("  screenshots: " + str(error))
            if recorder is not None:
                try:
                    recorder.stop()
                except Exception as error:
                    recording_error = str(error)
                    say("  screenstream stop: " + recording_error)

        artifact_error = None
        if recorder is not None:
            try:
                text = device.shell("cat " + marks_path)
                marks = parse_marks(text)
                diagnostics = parse_diagnostics(text)
                detail = ("; " + "; ".join(diagnostics)) if diagnostics else ""
                if not marks:
                    raise RuntimeError(
                        "the instrumentation wrote no screenstream marks to "
                        + marks_path + detail)
                names = {mark["name"] for mark in marks}
                if len(names) < expected_marks:
                    raise RuntimeError(
                        "%d test(s) ran but only %d test name(s) were marked in "
                        "%s: %s%s" % (expected_marks, len(names), marks_path,
                                      ", ".join(sorted(names)) or "none",
                                      detail))
                doc = attach_marks(recorder, marks)
                verify_recording(recorder, doc)
                say("  screenstream: %d test mark(s) on %s clock, %d frame(s) "
                    "in %s" % (len(marks), doc.get("clock", "ui_marker"),
                               len(doc.get("artifacts", {}).get("frames", [])),
                               run_dir))
                for diagnostic in diagnostics:
                    say("  screenstream diagnostic: " + diagnostic)
            except RuntimeError as error:
                artifact_error = str(error)
                say("FAIL: " + artifact_error)
            finally:
                device.shell("rm -f " + marks_path)

        if recording_error or artifact_error:
            say("\nFAIL: the screenstream recording is incomplete")
            return 1
        if not (ok_flow and ok_denied):
            say("\ndiagnostics: last 40 log lines")
            say(device.shell("logcat -d -t 40 -s FreebuffNative:I AndroidRuntime:E"))
            return 1
        return 0

    except Skip as reason:
        if args.require_device:
            say("FAIL: %s (--require-device: a skip is a failure)" % reason)
            return 1
        say("SKIP: " + str(reason))
        return 77
    except RuntimeError as error:
        say("FAIL: " + str(error))
        return 1


if __name__ == "__main__":
    sys.exit(main())
