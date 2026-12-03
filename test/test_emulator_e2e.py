#!/usr/bin/env python3
"""Deviceless checks for the emulator e2e wrapper.

No emulator, no adb and no KVM: a fake adb supplies the device table and the
getprop answers, a fake python3 turns the instrumentation call into an exit-77
skip, and the release fixture is the GitHub API's shape.  The hosted job still
needs a real AVD; these tests keep the fail-closed parts honest.
"""

import gzip
import hashlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SCRIPT = ROOT / "ci" / "emulator-e2e.sh"
PRESEED = ROOT / "ci" / "native-preseed.sh"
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

    def tagged_release(self, tag="v1.2.1", draft=False, prerelease=False):
        release = self.release()
        release.update({
            "tag_name": tag,
            "draft": draft,
            "prerelease": prerelease,
        })
        return release

    def app_release(self, tag="android-v0.3.0"):
        return {
            "tag_name": tag,
            "draft": False,
            "prerelease": False,
            "assets": [{
                "name": "freebuff-native-0.3.0.apk",
                "browser_download_url": "https://example.invalid/app.apk",
                "digest": "sha256:" + "d" * 64,
            }],
        }

    def test_a_newer_app_release_is_skipped_for_the_native_release(self):
        tag, name, url, sha256 = probe.native_release(
            [self.app_release(), self.tagged_release()])
        self.assertEqual("v1.2.1", tag)
        self.assertEqual("freebuff-native_1.1.0_x86_64.deb", name)
        self.assertEqual("https://example.invalid/x86.deb", url)
        self.assertEqual("a" * 64, sha256)

    def test_draft_and_prerelease_native_tags_are_skipped(self):
        tag, _, _, _ = probe.native_release([
            self.tagged_release("v9.0.0", draft=True),
            self.tagged_release("v8.0.0", prerelease=True),
            self.tagged_release(),
        ])
        self.assertEqual("v1.2.1", tag)

    def test_a_single_release_object_is_accepted(self):
        tag, _, _, _ = probe.native_release(self.tagged_release())
        self.assertEqual("v1.2.1", tag)

    def test_a_native_release_without_a_verified_deb_is_skipped(self):
        broken = self.tagged_release("v1.3.0")
        broken["assets"][1]["digest"] = ""
        tag, _, _, _ = probe.native_release([broken, self.tagged_release()])
        self.assertEqual("v1.2.1", tag)

    def test_no_usable_native_release_fails_closed(self):
        with self.assertRaises(probe.ProbeError) as caught:
            probe.native_release([self.app_release()])
        self.assertIn("no native release has a usable x86_64 .deb",
                      str(caught.exception))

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

    def test_the_native_release_cli_prints_tag_name_url_and_digest(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "releases.json"
            path.write_text(json.dumps([self.app_release(),
                                        self.tagged_release()]),
                            encoding="utf-8")
            done = subprocess.run(
                [sys.executable, str(PROBE), "native-release", "--json",
                 str(path), "--arch", "x86_64"],
                capture_output=True, text=True, timeout=30)
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertEqual(
            ["v1.2.1", "freebuff-native_1.1.0_x86_64.deb",
             "https://example.invalid/x86.deb", "a" * 64],
            done.stdout.strip().split("\t"))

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

    def test_the_install_uses_adb_shell_and_trusts_the_marker(self):
        # `adb exec-in` waits for stdin after the remote command exits, so a
        # complete install was reported as a 300s timeout (run 46883564911).
        # The install must use `adb shell`, which returns with the command, and
        # still read the blocker/marker from the device log before the status.
        text = SCRIPT.read_text(encoding="utf-8")
        self.assertIn("shell run-as", text)
        self.assertNotIn("exec-in run-as", text)
        marker = text.index('s/^NATIVE INSTALL BLOCKED: //p')
        self.assertLess(marker, text.index("case $status in", marker))
        self.assertIn('if [ -n "$blocker" ]', text)

    def test_the_e2e_installs_the_workspace_sigsys_shim(self):
        # Bun 1.3.x calls statx directly; Android's app seccomp policy traps it.
        # The e2e must build the workspace shim and hand it to the remote
        # installer before --download, or the app check only sees the older
        # prebuilt shim from the release deb.
        text = SCRIPT.read_text(encoding="utf-8")
        self.assertIn("shim/freebuff-spawn-shim.c", text)
        self.assertIn("FREEBUFF_SHIM_PREBUILT", text)
        self.assertIn("FREEBUFF_SHIM_LOG", text)
        remote = (ROOT / "ci" / "termux-native-install.sh").read_text(
            encoding="utf-8")
        self.assertIn("FREEBUFF_SHIM_PREBUILT", remote)
        self.assertLess(remote.index("FREEBUFF_SHIM_PREBUILT"),
                        remote.index('echo "== freebuff-native --download"'))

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

    def test_the_workflow_skip_names_the_explicit_skip_and_gate(self):
        native, reason = self.provisioning_skip("skip", "0")
        self.assertEqual("0", native)
        for needle in ("NATIVE_CHECK=skip", "explicitly skipped", "aarch64"):
            self.assertIn(needle, reason)
        for stale in ("opt-in", "#71", "#74"):
            self.assertNotIn(stale, reason)
        self.assertNotIn("--skip-native-check", reason)

    def test_the_cli_skip_reason_is_explicit(self):
        native, reason = self.provisioning_skip("required", "0")
        self.assertEqual("0", native)
        self.assertEqual(
            "--skip-native-check: the native install check was explicitly skipped",
            reason)

    def test_the_default_is_a_required_native_check(self):
        with tempfile.TemporaryDirectory() as directory:
            env = os.environ.copy()
            env["EMULATOR_OUT"] = directory
            env.pop("NATIVE_CHECK", None)
            done = subprocess.run(
                ["bash", "-c",
                 'source "$1"; printf "%s|%s" "$NATIVE" "$NATIVE_REASON"',
                 "_", str(SCRIPT)],
                env=env, capture_output=True, text=True, timeout=30)
        self.assertEqual(0, done.returncode, done.stderr)
        self.assertEqual("1|", done.stdout)


class NativeStatusTests(unittest.TestCase):
    def run_source(self, code, env=None):
        merged = os.environ.copy()
        if env:
            merged.update(env)
        return subprocess.run(
            ["bash", "-c", 'source "$1"; ' + code, "_", str(SCRIPT)],
            env=merged, capture_output=True, text=True, timeout=30)

    def test_a_complete_check_records_reason_seconds_and_cache(self):
        with tempfile.TemporaryDirectory() as directory:
            done = self.run_source(
                'record_native_status complete '
                '"freebuff-native --check exited 0" 42 hit',
                {"EMULATOR_OUT": directory})
            self.assertEqual(0, done.returncode, done.stderr)
            text = (Path(directory) / "native-check.txt").read_text(encoding="utf-8")
        self.assertEqual(
            "status=complete\n"
            "reason=freebuff-native --check exited 0\n"
            "seconds=42\n"
            "cache=hit\n", text)

    def test_a_required_timeout_is_fatal_and_names_the_stage_log(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "native-install.txt"
            log.write_text("== freebuff-native --download\n", encoding="utf-8")
            done = self.run_source(
                'NATIVE_TIMEOUT=300; require_native_complete 124 "$LOG"',
                {"EMULATOR_OUT": directory, "LOG": str(log)})
        self.assertNotEqual(0, done.returncode)
        self.assertIn("exceeded its 300s budget", done.stderr)
        self.assertIn("stage log", done.stderr)
        self.assertIn("native-install.txt", done.stderr)

    def test_a_zero_exit_without_the_marker_is_fatal(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "native-install.txt"
            log.write_text("== freebuff-native --check\n", encoding="utf-8")
            done = self.run_source(
                'require_native_complete 0 "$LOG"',
                {"EMULATOR_OUT": directory, "LOG": str(log)})
        self.assertNotEqual(0, done.returncode)
        self.assertIn("without the 'NATIVE INSTALL COMPLETE' marker", done.stderr)

    def test_a_blocked_dpkg_marker_is_fatal_and_names_the_package(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "native-install.txt"
            log.write_text(
                "NATIVE INSTALL BLOCKED: dpkg -i failed for "
                "/data/data/com.termux/files/home/freebuff-native.deb\n",
                encoding="utf-8")
            done = self.run_source(
                'require_native_complete 4 "$LOG"',
                {"EMULATOR_OUT": directory, "LOG": str(log)})
        self.assertNotEqual(0, done.returncode)
        self.assertIn("dpkg -i failed", done.stderr)
        self.assertIn("freebuff-native.deb", done.stderr)

    def test_a_nonzero_install_is_fatal(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "native-install.txt"
            log.write_text("boom\n", encoding="utf-8")
            done = self.run_source(
                'require_native_complete 1 "$LOG"',
                {"EMULATOR_OUT": directory, "LOG": str(log)})
        self.assertNotEqual(0, done.returncode)
        self.assertIn("native install failed (exit 1)", done.stderr)

    def test_a_native_die_writes_the_failed_status(self):
        with tempfile.TemporaryDirectory() as directory:
            done = self.run_source(
                'NATIVE_STAGE=1; die "dpkg -i failed for freebuff-native.deb"',
                {"EMULATOR_OUT": directory})
            text = (Path(directory) / "native-check.txt").read_text(
                encoding="utf-8")
        self.assertNotEqual(0, done.returncode)
        self.assertIn("status=failed", text)
        self.assertIn("dpkg -i failed for freebuff-native.deb", text)


class LoaderPatchTests(unittest.TestCase):
    """The x86_64 app seccomp workaround for Termux's glibc loader.

    The loader calls access(2) before LD_PRELOAD constructors run; Android's app
    policy traps that call for 64-bit processes.  The CI installer rewrites the
    fixed __access site to faccessat, verifies both digests and fails closed on
    any other loader.  These tests exercise the shell patch itself on a
    synthetic 285,680-byte fixture, so they need no emulator or real payload.
    """

    REMOTE = ROOT / "ci" / "termux-native-install.sh"
    LOADER = "ld-linux-x86-64.so.2"
    OFFSET = 0x274D0
    SIZE = 285680
    ORIGINAL = bytes.fromhex(
        "f3 0f 1e fa b8 15 00 00 00 0f 05 48 3d 00 f0 ff ff "
        "77 05 c3 0f 1f 40 00")
    PATCH = bytes.fromhex(
        "f3 0f 1e fa 89 f2 48 89 fe 6a 9c 5f b8 0d 01 00 00 "
        "0f 05 85 c0 78 01 c3")
    PATCH_OCTAL = (
        r"\0363\0017\0036\0372\0211\0362\0110\0211\0376\0152\0234\0137"
        r"\0270\0015\0001\0000\0000\0017\0005\0205\0300\0170\0001\0303")
    ORIGINAL_SHA = "34f2963710e5606e3598f00f16d5efb37b00d68b4d73bc45ac5ae1accc72a7f6"
    PATCHED_SHA = "ad6da47720793cdb5008934d4cd5c480a9673692d39e9b15d1ba63a878cc5b2d"

    def fixture(self):
        data = bytearray([0x90]) * self.SIZE
        data[self.OFFSET:self.OFFSET + len(self.ORIGINAL)] = self.ORIGINAL
        original = bytes(data)
        patched = bytearray(original)
        patched[self.OFFSET:self.OFFSET + len(self.PATCH)] = self.PATCH
        return original, hashlib.sha256(original).hexdigest(), \
            hashlib.sha256(patched).hexdigest()

    def run_patch(self, data, original_sha, patched_sha, loader=True):
        text = self.REMOTE.read_text(encoding="utf-8")
        start = text.index("sha256_of() {")
        end = text.index('\nif [ -n "${1:-}" ]; then', start)
        snippet = text[start:end]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            prefix = root / "prefix"
            libdir = prefix / "glibc" / "lib"
            libdir.mkdir(parents=True)
            path = libdir / self.LOADER
            if loader:
                path.write_bytes(data)
                path.chmod(0o700)
            script = root / "patch.sh"
            script.write_text(
                "set -euo pipefail\n"
                "uname() { printf '%s\\n' x86_64; }\n"
                "PREFIX=$TEST_PREFIX\n"
                "X86_64_LOADER=$TEST_LOADER\n"
                "X86_64_LOADER_SHA256=$TEST_ORIGINAL_SHA\n"
                "X86_64_LOADER_PATCHED_SHA256=$TEST_PATCHED_SHA\n"
                "X86_64_LOADER_PATCH_OFFSET=$TEST_OFFSET\n"
                "X86_64_LOADER_PATCH=$TEST_PATCH\n"
                + snippet + "\npatch_x86_64_loader\n",
                encoding="utf-8")
            env = os.environ.copy()
            env.update({
                "TEST_PREFIX": str(prefix),
                "TEST_LOADER": self.LOADER,
                "TEST_ORIGINAL_SHA": original_sha,
                "TEST_PATCHED_SHA": patched_sha,
                "TEST_OFFSET": str(self.OFFSET),
                "TEST_PATCH": self.PATCH_OCTAL,
            })
            done = subprocess.run(
                ["bash", str(script)], cwd=root, env=env,
                capture_output=True, text=True, timeout=30)
            after = path.read_bytes() if path.exists() else b""
        return done, after

    def test_the_constants_pin_the_published_loader_and_patch(self):
        text = self.REMOTE.read_text(encoding="utf-8")
        self.assertIn("X86_64_LOADER_SHA256=" + self.ORIGINAL_SHA, text)
        self.assertIn("X86_64_LOADER_PATCHED_SHA256=" + self.PATCHED_SHA, text)
        self.assertIn("X86_64_LOADER_PATCH_OFFSET=$((0x274d0))", text)
        self.assertIn("X86_64_LOADER_PATCH='" + self.PATCH_OCTAL + "'", text)
        self.assertEqual(self.PATCH, bytes.fromhex(
            "f30f1efa89f24889fe6a9c5fb80d010000"
            "0f0585c07801c3"))

    def test_the_patch_is_exact_and_idempotent(self):
        original, original_sha, patched_sha = self.fixture()
        done, after = self.run_patch(original, original_sha, patched_sha)
        self.assertEqual(0, done.returncode, done.stdout + done.stderr)
        self.assertIn("glibc loader patched", done.stdout)
        self.assertEqual(patched_sha, hashlib.sha256(after).hexdigest())
        self.assertEqual(self.PATCH, after[self.OFFSET:self.OFFSET + 24])

        done, after_again = self.run_patch(after, original_sha, patched_sha)
        self.assertEqual(0, done.returncode, done.stdout + done.stderr)
        self.assertIn("already patched", done.stdout)
        self.assertEqual(after, after_again)

    def test_a_different_loader_fails_closed_without_touching_it(self):
        original, original_sha, patched_sha = self.fixture()
        changed = bytearray(original)
        changed[self.OFFSET] ^= 0xFF
        done, after = self.run_patch(bytes(changed), original_sha, patched_sha)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("NATIVE INSTALL BLOCKED", done.stdout)
        self.assertIn("expected", done.stdout)
        self.assertEqual(bytes(changed), after)

    def test_a_missing_loader_fails_closed(self):
        _, original_sha, patched_sha = self.fixture()
        done, _ = self.run_patch(b"", original_sha, patched_sha, loader=False)
        self.assertNotEqual(0, done.returncode)
        self.assertIn("missing glibc loader", done.stdout)

    def test_the_patch_runs_before_the_fatal_app_check(self):
        text = self.REMOTE.read_text(encoding="utf-8")
        call = "if ! patch_x86_64_loader; then"
        self.assertLess(text.index('echo "== freebuff-native --download"'),
                        text.index(call))
        self.assertLess(text.index(call),
                        text.index("== app-like check environment"))
        self.assertIn(
            'NATIVE INSTALL BLOCKED: the app-like freebuff --version failed', text)
        self.assertIn("exit 11", text)
        self.assertNotIn(") || true\n\necho \"NATIVE INSTALL COMPLETE\"", text)


class EmulatorWorkflowTests(unittest.TestCase):
    def test_the_workflow_requires_the_native_check_on_push(self):
        workflow = (ROOT / ".github" / "workflows" / "emulator-e2e.yml").read_text(
            encoding="utf-8")
        self.assertIn("NATIVE_CHECK:", workflow)
        self.assertIn("native_check != 'true'", workflow)
        self.assertIn("&& 'skip' || 'required'", workflow)
        self.assertIn("ci/native-preseed.sh key", workflow)
        self.assertIn("actions/cache@v6", workflow)

    def test_the_emulator_exposes_the_cpu_features_the_bun_binary_uses(self):
        workflow = (ROOT / ".github" / "workflows" / "emulator-e2e.yml").read_text(
            encoding="utf-8")
        self.assertIn("-qemu -cpu max", workflow)
        # `-accel off` would be appended after `-qemu` and parsed by QEMU.
        self.assertIn("disable-linux-hw-accel: false", workflow)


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


class NativePreseedTests(unittest.TestCase):
    """The host cache is materialized, verified and re-fetched without a device."""

    VERSION = "0.2.38"
    NATIVE_VERSION = "v1.2.1"
    DEB_NAME = "glibc-runner_2.0-3_all.deb"

    @staticmethod
    def sha(data):
        return hashlib.sha256(data).hexdigest()

    def fixture(self, directory, extra_index=""):
        root = Path(directory)
        http = root / "http"
        index_dir = http / "glibc" / "dists" / "glibc" / "stable" / "binary-x86_64"
        deb_dir = http / "glibc" / "pool" / "stable" / "g" / "glibc-runner"
        index_dir.mkdir(parents=True)
        deb_dir.mkdir(parents=True)

        deb = b"the published glibc-runner package\n"
        (deb_dir / self.DEB_NAME).write_bytes(deb)
        packages = (
            "Package: glibc-runner\n"
            "Version: 2.0-3\n"
            "Filename: pool/stable/g/glibc-runner/%s\n"
            "SHA256: %s\n%s\n" % (self.DEB_NAME, self.sha(deb), extra_index))
        (index_dir / "Packages.gz").write_bytes(
            gzip.compress(packages.encode("utf-8")))

        # The freebuff archive has no ripgrep, so the preseed also resolves the
        # Termux main index and caches ripgrep plus its pcre2 dependency.
        termux_dir = http / "termux" / "dists" / "stable" / "main" \
            / "binary-x86_64"
        rg_dir = http / "termux" / "pool" / "main" / "r" / "ripgrep"
        pcre_dir = http / "termux" / "pool" / "main" / "p" / "pcre2"
        termux_dir.mkdir(parents=True)
        rg_dir.mkdir(parents=True)
        pcre_dir.mkdir(parents=True)
        tools = {
            "ripgrep_16.0.0_x86_64.deb": b"the published ripgrep package\n",
            "pcre2_10.49_x86_64.deb": b"the published pcre2 package\n",
        }
        (rg_dir / "ripgrep_16.0.0_x86_64.deb").write_bytes(
            tools["ripgrep_16.0.0_x86_64.deb"])
        (pcre_dir / "pcre2_10.49_x86_64.deb").write_bytes(
            tools["pcre2_10.49_x86_64.deb"])
        termux_packages = (
            "Package: ripgrep\n"
            "Version: 16.0.0\n"
            "Depends: pcre2\n"
            "Filename: pool/main/r/ripgrep/ripgrep_16.0.0_x86_64.deb\n"
            "SHA256: %s\n\n"
            "Package: pcre2\n"
            "Version: 10.49\n"
            "Filename: pool/main/p/pcre2/pcre2_10.49_x86_64.deb\n"
            "SHA256: %s\n"
            % (self.sha(tools["ripgrep_16.0.0_x86_64.deb"]),
               self.sha(tools["pcre2_10.49_x86_64.deb"])))
        (termux_dir / "Packages.gz").write_bytes(
            gzip.compress(termux_packages.encode("utf-8")))

        archive = io.BytesIO()
        with tarfile.open(fileobj=archive, mode="w:gz") as tar:
            for name, data in (
                    ("freebuff", b"\177ELF\002\001\001\0/lib/ld-linux-x86-64.so.2\0"),
                    ("tree-sitter.wasm", b"wasm\n")):
                info = tarfile.TarInfo(name)
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
        archive_bytes = archive.getvalue()
        archive_path = (http / "releases" / ("freebuff-v" + self.VERSION)
                        / "freebuff-linux-x64.tar.gz")
        archive_path.parent.mkdir(parents=True)
        archive_path.write_bytes(archive_bytes)

        metadata = {
            "name": "freebuff",
            "version": self.VERSION,
            "binaryChecksums": {"linux-x64": self.sha(archive_bytes)},
        }
        (http / "latest.json").write_text(
            json.dumps(metadata, separators=(",", ":")), encoding="utf-8")

        native_deb = b"the freebuff-native release package\n"
        native_path = http / "native" / "freebuff-native_1.2.1_x86_64.deb"
        native_path.parent.mkdir(parents=True)
        native_path.write_bytes(native_deb)
        app_path = http / "native" / "freebuff-native-0.3.0.apk"
        app_path.write_bytes(b"the android app package\n")
        # The app release is newer than the native package, as android-v0.3.0
        # is on the real repository; the list must not make it the preseed
        # source.
        app_release = {
            "tag_name": "android-v0.3.0",
            "name": "freebuff-native 0.3.0",
            "draft": False,
            "prerelease": False,
            "assets": [{
                "name": app_path.name,
                "browser_download_url": app_path.as_uri(),
                "digest": "sha256:" + self.sha(app_path.read_bytes()),
            }],
        }
        native_release = {
            "tag_name": self.NATIVE_VERSION,
            "name": "freebuff-native 1.2.1",
            "draft": False,
            "prerelease": False,
            "assets": [{
                "name": native_path.name,
                "browser_download_url": native_path.as_uri(),
                "digest": "sha256:" + self.sha(native_deb),
            }],
        }
        (http / "releases.json").write_text(
            json.dumps([app_release, native_release]), encoding="utf-8")

        env = os.environ.copy()
        env.update({
            "FREEBUFF_METADATA_URL": (http / "latest.json").as_uri(),
            "FREEBUFF_RELEASE_BASE": (http / "releases").as_uri(),
            "FREEBUFF_GLIBC_REPO": (http / "glibc").as_uri(),
            "FREEBUFF_TERMUX_REPO": (http / "termux").as_uri(),
            "FREEBUFF_NATIVE_RELEASE_API": (http / "releases.json").as_uri(),
            "FREEBUFF_GLIBC_MIN_PACKAGES": "1",
            "FREEBUFF_TERMUX_MIN_PACKAGES": "1",
            "RUNNER_OS": "TestOS",
            "RUNNER_ARCH": "TestArch",
        })
        return env, packages, deb, tools

    def preseed(self, env, *args):
        return subprocess.run(
            ["bash", str(PRESEED), *args], cwd=ROOT, env=env,
            capture_output=True, text=True, timeout=90)

    def key(self, env, scratch):
        done = self.preseed(env, "key", "--scratch", str(scratch))
        self.assertEqual(0, done.returncode, done.stderr)
        return done.stdout.strip()

    def materialize(self, env, payload, scratch, key=None, state=None):
        args = ["materialize", "--dir", str(payload), "--scratch", str(scratch)]
        if key:
            args += ["--key", key]
        if state:
            args += ["--state-file", str(state)]
        return self.preseed(env, *args)

    def test_the_key_names_the_index_freebuff_release_and_runner(self):
        with tempfile.TemporaryDirectory() as directory:
            env, packages, _, _ = self.fixture(directory)
            key = self.key(env, Path(directory) / "scratch")
            index_sha = self.sha(packages.encode("utf-8"))
        self.assertIn(index_sha, key)
        for needle in (self.VERSION, self.NATIVE_VERSION, "TestOS", "TestArch"):
            self.assertIn(needle, key)
        self.assertTrue(key.endswith("-v1"))
        self.assertNotIn("/", key)

    def test_the_key_selects_the_native_release_not_the_newer_app_release(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            env, _, _, _ = self.fixture(root)
            scratch = root / "scratch"
            key = self.key(env, scratch)
            expected = (scratch / "expected.env").read_text(encoding="utf-8")
        self.assertIn(self.NATIVE_VERSION, key)
        self.assertNotIn("android-v0.3.0", key)
        self.assertIn("NATIVE_RELEASE_VERSION=v1.2.1", expected)
        self.assertIn("NATIVE_DEB_NAME=freebuff-native_1.2.1_x86_64.deb",
                      expected)

    def test_a_miss_materializes_and_a_hit_reuses_the_cache(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            env, packages, deb, tools = self.fixture(root)
            scratch = root / "scratch"
            payload = root / "payload"
            state = root / "state"
            key = self.key(env, scratch)

            first = self.materialize(env, payload, scratch, key, state)
            self.assertEqual(0, first.returncode, first.stderr)
            self.assertIn("cache=miss", state.read_text(encoding="utf-8"))
            self.assertEqual(
                self.sha(packages.encode("utf-8")),
                self.sha((payload / "Packages.x86_64").read_bytes()))
            self.assertTrue((payload / ".complete").is_file())
            self.assertTrue((payload / "debs" / self.DEB_NAME).is_file())
            self.assertTrue((payload / "Packages.termux").is_file())
            self.assertTrue((payload / "tools").is_dir())
            for name, data in tools.items():
                self.assertEqual(data, (payload / "tools" / name).read_bytes())
            self.assertIn("tools_debs=2",
                          (payload / ".complete").read_text(encoding="utf-8"))
            self.assertTrue((payload / "freebuff-linux-x64.tar.gz").is_file())
            self.assertTrue((payload / "freebuff-latest.json").is_file())
            self.assertTrue((payload / "freebuff-native.deb").is_file())

            second = self.materialize(env, payload, scratch, key, state)
            self.assertEqual(0, second.returncode, second.stderr)
            self.assertIn("cache=hit", state.read_text(encoding="utf-8"))
            self.assertNotIn("materializing the x86_64", second.stderr)
            self.assertEqual(deb, (payload / "debs" / self.DEB_NAME).read_bytes())

    def test_a_partial_cache_is_discarded_and_refetched(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            env, _, deb, _ = self.fixture(root)
            scratch = root / "scratch"
            payload = root / "payload"
            state = root / "state"
            key = self.key(env, scratch)
            self.assertEqual(0, self.materialize(env, payload, scratch, key).returncode)

            (payload / ".complete").unlink()
            (payload / "debs" / self.DEB_NAME).unlink()
            done = self.materialize(env, payload, scratch, key, state)
            self.assertEqual(0, done.returncode, done.stderr)
            self.assertIn("discarding a partial or corrupt payload cache",
                          done.stderr)
            self.assertIn("cache=miss", state.read_text(encoding="utf-8"))
            self.assertEqual(deb, (payload / "debs" / self.DEB_NAME).read_bytes())

    def test_a_corrupt_deb_is_discarded_and_refetched(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            env, _, deb, _ = self.fixture(root)
            scratch = root / "scratch"
            payload = root / "payload"
            state = root / "state"
            key = self.key(env, scratch)
            self.assertEqual(0, self.materialize(env, payload, scratch, key).returncode)

            (payload / "debs" / self.DEB_NAME).write_bytes(b"corrupt\n")
            done = self.materialize(env, payload, scratch, key, state)
            self.assertEqual(0, done.returncode, done.stderr)
            self.assertIn("glibc package checksum mismatch", done.stderr)
            self.assertIn("discarding a partial or corrupt payload cache",
                          done.stderr)
            self.assertIn("cache=miss", state.read_text(encoding="utf-8"))
            self.assertEqual(deb, (payload / "debs" / self.DEB_NAME).read_bytes())

    def test_a_changed_index_produces_a_new_key(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            env, _, _, _ = self.fixture(root)
            first = self.key(env, root / "scratch-one")
            index = root / "http" / "glibc" / "dists" / "glibc" / "stable" \
                / "binary-x86_64" / "Packages.gz"
            packages = gzip.decompress(index.read_bytes()).decode("utf-8")
            packages += ("\nPackage: extra\nVersion: 1\n"
                         "Filename: pool/extra.deb\nSHA256: " + "0" * 64 + "\n")
            index.write_bytes(gzip.compress(packages.encode("utf-8")))
            second = self.key(env, root / "scratch-two")
        self.assertNotEqual(first, second)

    def test_a_corrupt_ripgrep_deb_is_discarded_and_refetched(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            env, _, _, tools = self.fixture(root)
            scratch = root / "scratch"
            payload = root / "payload"
            state = root / "state"
            key = self.key(env, scratch)
            self.assertEqual(0, self.materialize(env, payload, scratch, key).returncode)

            name = "ripgrep_16.0.0_x86_64.deb"
            (payload / "tools" / name).write_bytes(b"corrupt\n")
            done = self.materialize(env, payload, scratch, key, state)
            self.assertEqual(0, done.returncode, done.stderr)
            self.assertIn("ripgrep package checksum mismatch", done.stderr)
            self.assertIn("discarding a partial or corrupt payload cache",
                          done.stderr)
            self.assertIn("cache=miss", state.read_text(encoding="utf-8"))
            self.assertEqual(tools[name], (payload / "tools" / name).read_bytes())

    def test_a_changed_tools_index_produces_a_new_key(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            env, _, _, _ = self.fixture(root)
            first = self.key(env, root / "scratch-one")
            index = root / "http" / "termux" / "dists" / "stable" / "main" \
                / "binary-x86_64" / "Packages.gz"
            packages = gzip.decompress(index.read_bytes()).decode("utf-8")
            packages += ("\nPackage: extra\nVersion: 1\n"
                         "Filename: pool/extra.deb\nSHA256: " + "0" * 64 + "\n")
            index.write_bytes(gzip.compress(packages.encode("utf-8")))
            second = self.key(env, root / "scratch-two")
        self.assertNotEqual(first, second)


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
        self.assertNotIn("TerminalPaneTest", module.UI_ONLY_CLASSES)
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
