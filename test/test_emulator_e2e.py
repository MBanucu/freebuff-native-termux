#!/usr/bin/env python3
"""Deviceless checks for the emulator e2e wrapper.

No emulator, no adb and no KVM: a fake adb supplies the device table and the
getprop answers, a fake python3 turns the instrumentation call into an exit-77
skip, and the release fixture is the GitHub API's shape.  The hosted job still
needs a real AVD; these tests keep the fail-closed parts honest.
"""

import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SCRIPT = ROOT / "ci" / "emulator-e2e.sh"
PROBE = ROOT / "ci" / "emulator_probe.py"
E2E = ROOT / "test" / "android-e2e.py"

sys.path.insert(0, str(ROOT / "ci"))
import emulator_probe as probe  # noqa: E402

FAKE_ADB = """#!/bin/sh
if [ "$1" = "devices" ]; then
    printf 'List of devices attached\\n'
    printf '%s\\n' "${FAKE_ADB_DEVICES:-}"
    exit 0
fi
for arg in "$@"; do
    case $arg in
        ro.build.version.sdk) echo 35; exit 0 ;;
        ro.product.cpu.abi) echo x86_64; exit 0 ;;
        ro.product.model) echo Fake_API_35; exit 0 ;;
        pm)
            if [ "${FAKE_TERMUX:-0}" = 1 ]; then
                echo 'package:com.termux'
            fi
            exit 0
            ;;
    esac
done
exit 0
"""

FAKE_PYTHON = """#!/bin/sh
for arg in "$@"; do
    case $arg in
        *android-e2e.py)
            echo 'SKIP: the fake python3 turned the instrumentation call into a skip'
            exit 77
            ;;
    esac
done
exec "${REAL_PYTHON}" "$@"
"""


def write_executable(path, text):
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def fake_tools(directory, devices="", skip_e2e=False, termux=False):
    """A PATH with a fake adb and, optionally, a python that skips the e2e."""
    bin_dir = Path(directory) / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    write_executable(bin_dir / "adb", FAKE_ADB)
    if skip_e2e:
        write_executable(bin_dir / "python3", FAKE_PYTHON)
    env = os.environ.copy()
    env["PATH"] = str(bin_dir) + os.pathsep + env.get("PATH", "")
    env["FAKE_ADB_DEVICES"] = devices
    env["FAKE_TERMUX"] = "1" if termux else "0"
    env["REAL_PYTHON"] = sys.executable
    env["EMULATOR_E2E_CACHE"] = str(Path(directory) / "cache")
    return env


def run_wrapper(args, env, timeout=90):
    return subprocess.run(["bash", str(SCRIPT), *args], cwd=ROOT, env=env,
                          capture_output=True, text=True, timeout=timeout)


class ProbeTests(unittest.TestCase):
    def test_an_attached_emulator_is_selected(self):
        devices = ("List of devices attached\n"
                   "0123456789ABCDEF\tdevice\n"
                   "emulator-5554\tdevice\n")
        self.assertEqual("emulator-5554", probe.attached_emulator(devices))

    def test_a_physical_serial_does_not_satisfy_the_gate(self):
        with self.assertRaises(probe.ProbeError):
            probe.attached_emulator("List of devices attached\n0123\tdevice\n")

    def test_an_offline_emulator_is_not_attached(self):
        with self.assertRaises(probe.ProbeError):
            probe.attached_emulator(
                "List of devices attached\nemulator-5554\toffline\n")

    def release(self, digest="sha256:" + "a" * 64, arch="x86_64"):
        return {
            "assets": [
                {"name": "freebuff-native_1.1.0_aarch64.deb",
                 "browser_download_url": "https://example.invalid/arm.deb",
                 "digest": "sha256:" + "b" * 64},
                {"name": "freebuff-native_1.1.0_%s.deb" % arch,
                 "browser_download_url": "https://example.invalid/x86.deb",
                 "digest": digest},
                {"name": "freebuff-repo_all.deb",
                 "browser_download_url": "https://example.invalid/repo.deb",
                 "digest": "sha256:" + "c" * 64},
            ]
        }

    def test_the_x86_64_deb_is_selected_with_its_digest(self):
        name, url, sha256 = probe.deb_asset(self.release())
        self.assertEqual("freebuff-native_1.1.0_x86_64.deb", name)
        self.assertEqual("https://example.invalid/x86.deb", url)
        self.assertEqual("a" * 64, sha256)

    def test_a_deb_without_a_digest_is_refused(self):
        with self.assertRaises(probe.ProbeError) as caught:
            probe.deb_asset(self.release(digest=""))
        self.assertIn("sha256", str(caught.exception))

    def test_a_release_without_the_architecture_is_refused(self):
        with self.assertRaises(probe.ProbeError) as caught:
            probe.deb_asset(self.release(arch="arm64"))
        self.assertIn("x86_64", str(caught.exception))

    def test_two_x86_64_debs_are_ambiguous(self):
        release = self.release()
        release["assets"].append(release["assets"][1])
        with self.assertRaises(probe.ProbeError) as caught:
            probe.deb_asset(release)
        self.assertIn("more than one", str(caught.exception))

    def test_the_release_cli_prints_a_tab_separated_line(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "release.json"
            path.write_text(json.dumps(self.release()), encoding="utf-8")
            done = subprocess.run(
                [sys.executable, str(PROBE), "release", "--json", str(path),
                 "--arch", "x86_64"],
                capture_output=True, text=True, timeout=30)
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertEqual(3, len(done.stdout.strip().split("\t")))

    def test_the_emulator_cli_reads_stdin(self):
        done = subprocess.run(
            [sys.executable, str(PROBE), "emulator", "--devices", "-"],
            input="List of devices attached\nemulator-5554\tdevice\n",
            capture_output=True, text=True, timeout=30)
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertEqual("emulator-5554", done.stdout.strip())


class WrapperPreflightTests(unittest.TestCase):
    def test_syntax(self):
        done = subprocess.run(["bash", "-n", str(SCRIPT)],
                              capture_output=True, text=True)
        self.assertEqual(0, done.returncode, done.stderr)

    def test_no_attached_emulator_fails_the_preflight(self):
        with tempfile.TemporaryDirectory() as directory:
            env = fake_tools(directory, devices="")
            done = run_wrapper(["--preflight", "--out",
                                str(Path(directory) / "out")], env)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("no attached emulator", done.stderr)
        self.assertNotIn("preflight ok", done.stdout)

    def test_a_physical_serial_does_not_pass_the_preflight(self):
        with tempfile.TemporaryDirectory() as directory:
            env = fake_tools(directory, devices="0123456789ABCDEF\tdevice")
            done = run_wrapper(["--preflight", "--out",
                                str(Path(directory) / "out")], env)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("no attached emulator", done.stderr)

    def test_an_attached_emulator_passes_the_preflight(self):
        with tempfile.TemporaryDirectory() as directory:
            env = fake_tools(directory, devices="emulator-5554\tdevice")
            done = run_wrapper(["--preflight", "--out",
                                str(Path(directory) / "out")], env)
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertIn("preflight ok: emulator-5554", done.stdout)

    def test_a_non_x86_64_emulator_is_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            bin_dir = Path(directory) / "bin"
            env = fake_tools(directory, devices="emulator-5554\tdevice")
            (bin_dir / "adb").write_text(
                FAKE_ADB.replace("echo x86_64", "echo arm64-v8a"),
                encoding="utf-8")
            (bin_dir / "adb").chmod(0o755)
            done = run_wrapper(["--preflight", "--out",
                                str(Path(directory) / "out")], env)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("x86_64 compatibility coverage", done.stderr)

    def test_the_install_keeps_stdin_and_trusts_the_marker(self):
        # `adb exec-in` closes the session when it sees stdin EOF: `</dev/null`
        # returned 0 before the remote script ran (run 46303273180). stdin must
        # stay attached, and the marker written by the install script must be
        # read before the exit code, because a remote script that fails has
        # returned 0 over exec-in before.
        text = SCRIPT.read_text(encoding="utf-8")
        self.assertNotIn('"${install_args[@]}" </dev/null', text)
        marker = text.index('s/^NATIVE INSTALL BLOCKED: //p')
        self.assertLess(marker, text.index("case $status in", marker))
        self.assertIn('if [ -n "$blocker" ]', text)

    def test_a_non_positive_native_timeout_is_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            env = fake_tools(directory)
            done = run_wrapper(["--native-timeout", "0"], env)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("positive integer", done.stderr)


class TermuxPropertiesRetryTests(unittest.TestCase):
    EXAMPLE = "89094537f49531dc9b380a0dec3a441b2fb92577e0a4f1db505790eb8b7025b0"
    REMOTE = "/data/data/com.termux/files/home/.termux/termux.properties"
    LOCAL = b"allow-external-apps=true\n"
    EXPECTED = hashlib.sha256(LOCAL).hexdigest()

    def push(self, directory, digests, attempts=None):
        """Run push_termux_file against a fake adb returning the given hashes."""
        bin_dir = Path(directory) / "bin"
        bin_dir.mkdir(parents=True)
        state = Path(directory) / "hash-count"
        state.write_text("0\n", encoding="utf-8")
        digest_file = Path(directory) / "digests"
        digest_file.write_text("\n".join(digests) + "\n", encoding="utf-8")
        write_executable(bin_dir / "adb", f"""#!/bin/sh
state="{state}"
digests="{digest_file}"
case " $* " in
    *sha256sum*)
        n=$(cat "$state" 2>/dev/null || printf 0)
        n=$((n + 1))
        printf '%s\\n' "$n" > "$state"
        digest=$(sed -n "${{n}}p" "$digests")
        [ -n "$digest" ] || digest=$(tail -n 1 "$digests")
        printf '%s  %s\\n' "$digest" "{self.REMOTE}"
        ;;
esac
exit 0
""")
        out = Path(directory) / "out"
        out.mkdir()
        local = Path(directory) / "termux.properties"
        local.write_bytes(self.LOCAL)
        env = os.environ.copy()
        env["PATH"] = str(bin_dir) + os.pathsep + env.get("PATH", "")
        env["EMULATOR_OUT"] = str(out)
        code = 'source "$1"; SERIAL=emulator-5554; push_termux_file "$2" "$3"'
        args = ["bash", "-c", code, "_", str(SCRIPT), str(local), self.REMOTE]
        if attempts is not None:
            code = ('source "$1"; SERIAL=emulator-5554; '
                    'push_termux_file "$2" "$3" "$4"')
            args = ["bash", "-c", code, "_", str(SCRIPT), str(local),
                    self.REMOTE, str(attempts)]
        done = subprocess.run(args, cwd=ROOT, env=env, capture_output=True,
                              text=True, timeout=30)
        checks = int(state.read_text(encoding="utf-8").strip())
        return done, checks, out

    def test_a_late_bootstrap_copy_is_retried(self):
        with tempfile.TemporaryDirectory() as directory:
            done, checks, out = self.push(
                directory, [self.EXAMPLE, self.EXPECTED], attempts=3)
            log = (out / "run.log").read_text(encoding="utf-8")
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertEqual(2, checks)
        self.assertIn(self.EXAMPLE, log)
        self.assertIn("attempt 1/3", log)
        self.assertIn("retrying in 1 s", log)

    def test_a_permanent_mismatch_still_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            done, checks, _ = self.push(directory, [self.EXAMPLE], attempts=3)
        self.assertNotEqual(0, done.returncode)
        self.assertEqual(3, checks)
        self.assertIn("Termux:" + self.REMOTE, done.stderr)
        self.assertIn(self.EXAMPLE, done.stderr)
        self.assertIn(self.EXPECTED, done.stderr)

    def test_the_default_is_a_single_attempt(self):
        with tempfile.TemporaryDirectory() as directory:
            done, checks, _ = self.push(directory, [self.EXAMPLE])
        self.assertNotEqual(0, done.returncode)
        self.assertEqual(1, checks)


class NativeSkipReasonTests(unittest.TestCase):
    def provisioning_skip(self, native_check, native):
        with tempfile.TemporaryDirectory() as directory:
            env = os.environ.copy()
            env["EMULATOR_OUT"] = directory
            env["NATIVE_CHECK"] = native_check
            env.pop("NATIVE_REASON", None)
            done = subprocess.run(
                ["bash", "-c",
                 'source "$1"; NATIVE=$3; skip_native_in_provisioning; '
                 'printf "\\nRESULT:%s|%s" "$NATIVE" "$NATIVE_REASON"',
                 "_", str(SCRIPT), native_check, native],
                env=env, capture_output=True, text=True, timeout=30)
        self.assertEqual(0, done.returncode, done.stderr)
        result = done.stdout.rsplit("RESULT:", 1)[1]
        return result.split("|", 1)

    def test_the_workflow_skip_names_the_opt_in_issues_and_gate(self):
        native, reason = self.provisioning_skip("skip", "0")
        self.assertEqual("0", native)
        for needle in ("NATIVE_CHECK=skip", "opt-in", "#71", "#74", "aarch64"):
            self.assertIn(needle, reason)
        self.assertNotIn("--skip-native-check", reason)

    def test_the_cli_skip_reason_is_unchanged(self):
        native, reason = self.provisioning_skip("required", "0")
        self.assertEqual("0", native)
        self.assertEqual(
            "--skip-native-check: the native install check is a follow-up",
            reason)


class WrapperExitHandlingTests(unittest.TestCase):
    def test_check_test_status_passes_zero(self):
        done = subprocess.run(
            ["bash", "-c", "source '%s'; check_test_status 0" % SCRIPT],
            capture_output=True, text=True, timeout=30)
        self.assertEqual(0, done.returncode, done.stderr)

    def test_check_test_status_turns_77_into_a_failure(self):
        done = subprocess.run(
            ["bash", "-c", "source '%s'; check_test_status 77" % SCRIPT],
            capture_output=True, text=True, timeout=30)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("exit 77", done.stderr)
        self.assertIn("skip is a failure", done.stderr)

    def test_check_test_status_turns_any_failure_into_a_failure(self):
        done = subprocess.run(
            ["bash", "-c", "source '%s'; check_test_status 1" % SCRIPT],
            capture_output=True, text=True, timeout=30)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("failed (exit 1)", done.stderr)

    def make_apks(self, directory):
        apk = Path(directory) / "app-debug.apk"
        test_apk = Path(directory) / "app-debug-androidTest.apk"
        apk.write_bytes(b"apk")
        test_apk.write_bytes(b"test-apk")
        return apk, test_apk

    def test_a_77_from_the_e2e_script_fails_the_wrapper(self):
        with tempfile.TemporaryDirectory() as directory:
            env = fake_tools(directory, devices="emulator-5554\tdevice",
                             skip_e2e=True)
            apk, test_apk = self.make_apks(directory)
            done = run_wrapper([
                "--no-build", "--no-provision",
                "--out", str(Path(directory) / "out"),
                "--apk", str(apk), "--test-apk", str(test_apk),
            ], env)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("exit 77", done.stderr)
        self.assertIn("skip is a failure", done.stderr)

    def test_a_missing_termux_fails_the_wrapper(self):
        with tempfile.TemporaryDirectory() as directory:
            env = fake_tools(directory, devices="emulator-5554\tdevice",
                             termux=False)
            apk, test_apk = self.make_apks(directory)
            done = run_wrapper([
                "--no-build", "--no-provision",
                "--out", str(Path(directory) / "out"),
                "--apk", str(apk), "--test-apk", str(test_apk),
            ], env)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("Termux is not installed", done.stdout)
        self.assertIn("--require-device", done.stdout)


class AndroidE2ESkipTests(unittest.TestCase):
    def test_the_ui_only_filter_names_the_native_free_tests(self):
        spec = importlib.util.spec_from_file_location("android_e2e", E2E)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertIn("SetupFlowTest#aHomeShowsPreflightStatusAndActions",
                      module.UI_ONLY_CLASSES)
        self.assertIn("SetupFlowTest#bConsentShowsTheDownloadSourcesAndCommand",
                      module.UI_ONLY_CLASSES)
        self.assertIn("SetupFlowTest#dMenuAndAboutShowThePackagedVersionAndRecipe",
                      module.UI_ONLY_CLASSES)
        self.assertIn("TerminalPaneTest", module.UI_ONLY_CLASSES)
        self.assertNotIn("cCheckRendersTheStatusCard", module.UI_ONLY_CLASSES)

    def test_without_require_device_a_missing_device_is_a_77(self):
        with tempfile.TemporaryDirectory() as directory:
            env = fake_tools(directory, devices="")
            done = subprocess.run([sys.executable, str(E2E)], cwd=ROOT, env=env,
                                  capture_output=True, text=True, timeout=60)
        self.assertEqual(77, done.returncode, done.stderr)
        self.assertIn("SKIP:", done.stdout)

    def test_require_device_turns_the_skip_into_a_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            env = fake_tools(directory, devices="")
            done = subprocess.run(
                [sys.executable, str(E2E), "--require-device"], cwd=ROOT,
                env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(1, done.returncode, done.stderr)
        self.assertIn("FAIL:", done.stdout)
        self.assertIn("--require-device", done.stdout)


class AndroidE2ERecordingTests(unittest.TestCase):
    @staticmethod
    def module():
        spec = importlib.util.spec_from_file_location("android_e2e", E2E)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    class FakeRun:
        """Only the two members attach_marks and verify_recording use."""

        def __init__(self, out):
            self.out = Path(out)

        def mark_frame(self, mark):
            name = mark["name"].replace("#", "_")
            frame = self.out / "frames" / (name + ".png")
            frame.parent.mkdir(parents=True, exist_ok=True)
            frame.write_bytes(b"png\n")
            return frame

    def test_marks_keep_the_device_clock_and_get_one_frame_each(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            (out / "screen.mp4").write_bytes(b"mp4\n")
            (out / "index.csv").write_text("n,device_ns\n", encoding="utf-8")
            (out / "run.json").write_text(json.dumps({
                "source": "screenstream",
                "recording_from_ns": 1_000,
                "artifacts": {"ui": {"index": "index.csv"}},
            }), encoding="utf-8")
            run = self.FakeRun(out)
            doc = self.module().attach_marks(run, [
                {"kind": "start", "name": "SetupFlowTest#a", "device_ns": 1_500,
                 "n": 3, "revision": 7},
                {"kind": "failed", "name": "SetupFlowTest#a", "device_ns": 2_000},
            ])
            self.assertEqual([500, 1_000],
                             [mark["offset_ns"] for mark in doc["marks"]])
            self.assertEqual("instrumentation start", doc["marks"][0]["note"])
            self.assertEqual("SetupFlowTest#a#failed", doc["marks"][1]["name"])
            self.assertEqual("ui_marker", doc["clock"])
            self.assertEqual(["ui_marker", "ui_marker"],
                             [mark["clock"] for mark in doc["marks"]])
            self.assertEqual(2, len(doc["artifacts"]["frames"]))
            for name in doc["artifacts"]["frames"]:
                self.assertTrue((out / name).is_file())
            self.module().verify_recording(run, doc)

    def test_a_fallback_mark_names_the_device_elapsed_clock(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            (out / "screen.mp4").write_bytes(b"mp4\n")
            (out / "index.csv").write_text("n,device_ns\n", encoding="utf-8")
            (out / "run.json").write_text(json.dumps({
                "source": "screenstream",
                "recording_from_ns": 1_000,
                "artifacts": {"ui": {"index": "index.csv"}},
            }), encoding="utf-8")
            doc = self.module().attach_marks(self.FakeRun(out), [
                {"kind": "start", "name": "SetupFlowTest#a", "device_ns": 1_500,
                 "clock": "device_elapsed"},
                {"kind": "failed", "name": "SetupFlowTest#a", "device_ns": 2_000,
                 "clock": "ui_marker"},
            ])
            self.assertEqual("mixed", doc["clock"])
            self.assertEqual(["device_elapsed", "ui_marker"],
                             [mark["clock"] for mark in doc["marks"]])

    def test_verify_recording_fails_closed_without_an_mp4(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            (out / "index.csv").write_text("n,device_ns\n", encoding="utf-8")
            (out / "run.json").write_text(json.dumps({
                "source": "screenstream",
                "recording_from_ns": 1_000,
                "artifacts": {"ui": {"index": "index.csv"}},
            }), encoding="utf-8")
            with self.assertRaises(RuntimeError) as failed:
                self.module().verify_recording(self.FakeRun(out), {
                    "source": "screenstream",
                    "recording_from_ns": 1_000,
                    "artifacts": {"ui": {"index": "index.csv"}},
                })
            self.assertIn("missing screen.mp4", str(failed.exception))

    def test_the_instrumentation_mark_parser_keeps_names_and_the_device_clock(self):
        marks = self.module().parse_marks(
            "start\tSetupFlowTest#aHomeShowsPreflightStatusAndActions\t100\t3\t7\n"
            "failed\tSetupFlowTest#aHomeShowsPreflightStatusAndActions\t200\t\t\n"
            "start\tDeniedPermissionTest#asks\t300\t\t\tdevice_elapsed\n"
            "not a mark\n")
        self.assertEqual(3, len(marks))
        self.assertEqual("start", marks[0]["kind"])
        self.assertEqual("SetupFlowTest#aHomeShowsPreflightStatusAndActions",
                         marks[0]["name"])
        self.assertEqual(100, marks[0]["device_ns"])
        self.assertEqual(3, marks[0]["n"])
        self.assertEqual(7, marks[0]["revision"])
        self.assertEqual("ui_marker", marks[0]["clock"])
        self.assertEqual("failed", marks[1]["kind"])
        self.assertNotIn("n", marks[1])
        self.assertEqual("ui_marker", marks[1]["clock"])
        self.assertEqual("device_elapsed", marks[2]["clock"])

    def test_a_diagnostic_row_is_not_a_mark_but_names_the_cause(self):
        text = (
            "diag\tSetupFlowTest#a\tui_marker failed: "
            "java.lang.IllegalStateException: Could not find provider\n"
            "start\tSetupFlowTest#a\t100\t\t\tdevice_elapsed\n")
        module = self.module()
        self.assertEqual(
            ["SetupFlowTest#a: ui_marker failed: java.lang.IllegalStateException: "
             "Could not find provider"],
            module.parse_diagnostics(text))
        self.assertEqual(1, len(module.parse_marks(text)))

    def test_a_line_without_a_device_clock_is_not_a_mark(self):
        marks = self.module().parse_marks(
            "start\tSetupFlowTest#aHomeShowsPreflightStatusAndActions\tunknown\n"
            "start\tDeniedPermissionTest#asks\t\n")
        self.assertEqual([], marks)

    def test_the_instrumentation_uses_the_non_suppressing_runner(self):
        module = self.module()
        self.assertEqual(
            "io.github.mbanucu.freebuffnative.test/"
            "io.github.mbanucu.freebuffnative.ScreenstreamTestRunner",
            module.RUNNER)
        gradle = (ROOT / "android" / "app" / "build.gradle.kts").read_text(
            encoding="utf-8")
        self.assertIn(
            '"io.github.mbanucu.freebuffnative.ScreenstreamTestRunner"', gradle)

    def test_the_mark_bridge_captures_stderr_and_falls_back_to_the_device_clock(self):
        source = (
            ROOT / "android" / "app" / "src" / "androidTest" / "java"
            / "io" / "github" / "mbanucu" / "freebuffnative"
            / "ScreenstreamRule.java").read_text(encoding="utf-8")
        self.assertIn("executeShellCommandRwe", source)
        self.assertIn("SystemClock.elapsedRealtimeNanos()", source)
        self.assertIn("device_elapsed", source)
        self.assertIn('"diag\\t"', source)

    def test_the_runner_count_is_read_from_pass_and_fail_output(self):
        module = self.module()
        self.assertEqual(3, module.test_count("OK (3 tests)\n"))
        self.assertEqual(3, module.test_count(
            "FAILURES!!!\nTests run: 3, Failures: 1\n"))
        self.assertEqual(0, module.test_count("INSTRUMENTATION_FAILED: nothing"))

    def test_the_python_pin_matches_the_workflow(self):
        module = self.module()
        workflow = (ROOT / ".github" / "workflows" / "emulator-e2e.yml").read_text(
            encoding="utf-8")
        self.assertEqual("0.6.2", module.SCREENSTREAM_VERSION)
        self.assertIn(module.SCREENSTREAM_SHA256, workflow)
        self.assertIn("screenstream-client==" + module.SCREENSTREAM_VERSION,
                      workflow)


if __name__ == "__main__":
    unittest.main()
