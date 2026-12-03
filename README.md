# freebuff-native-termux

![The Freebuff TUI in Termux: the block-letter Freebuff banner, a notice saying it may use data for AI training, the prompt "Enter a coding task or / for commands", and a footer naming the model](docs/images/tui-prompt.png)

Run the Freebuff CLI natively inside Termux: glibc-runner plus the pristine
upstream binary, on the Android kernel, with no proot and no ptrace.

| path | what it is |
| --- | --- |
| `freebuff-native-termux.sh` | the installer entry point: arguments, paths, main flow |
| `lib/` | the installer's modules, one per concern: `common`, `termux`, `glibc`, `config`, `release`, `shim`, `wrapper` |
| `shim/freebuff-spawn-shim.c` | the `LD_PRELOAD` object that repairs freebuff's broker re-exec (upstream #1688) |
| `packaging/termux/build-deb.sh` | builds the Termux `.deb` (installer + prebuilt shim, no 136 MB payload) |
| `packaging/termux/templates/` | control file, maintainer scripts and launcher, rendered by the builder |
| `packaging/termux/repo/` | APT repository builder, `freebuff-repo` setup package, Pages index |
| `tur/freebuff-native/build.sh` | TUR recipe draft, ready to copy into a TUR pull request |
| `android/` | `freebuff-termux-setup`, the setup companion app for an F-Droid listing: detects Termux, consents, sends one command; built in CI and tested on a device |
| `ci/emulator-e2e.sh` | hosted x86_64 emulator e2e: Termux, the package, the app and its instrumentation tests |
| `tools/termux-build.sh` | first-run Android build on Termux: resolves the SDK, points AGP at the bionic aapt2, runs the wrapper |
| `docs/termux-build.md` | Termux build notes, toolchain decision and configuration-cache measurements |
| `test/installer-test.sh` | the installer test runner; cases live in `test/installer/` |
| `test/host-runtime-test.sh` | the x86_64 host proof: real release archive, published glibc index, closure, extracted loader and `freebuff --version` |
| `test/shim-test.sh` | behavioural tests for the shim, with two small C fixtures in `test/shim/` |
| `test/package-test.sh` | builds a package with a throwaway prefix and inspects its contents |
| `test/repo-test.sh` | apt indexes, checksums, signatures and the setup package |
| `test/tur-test.sh` | runs the TUR recipe's install step against a throwaway prefix |
| `.github/workflows/test.yml` | syntax, ShellCheck, tests and packaging on x86_64 and arm64 |
| `.github/workflows/emulator-e2e.yml` | post-merge x86_64 emulator job: Termux, the package and the app tests |
| `.github/workflows/host-runtime.yml` | main/PR x86_64 host runtime proof with a version+index-keyed cache |
| `.github/workflows/android.yml` | PR debug build and `F-Droid metadata`, plus the `Termux smoke build` on the self-hosted phone runner |
| `.github/workflows/apt-repo.yml` | builds both architectures, signs and publishes the APT repository |
| `docs/investigation.md` | the investigation: why the released binary cannot run as-is, every step, and what was actually observed on an unrooted device |
| `fdroiddata/` | ready-to-submit F-Droid metadata and the merge-request text |
| `docs/distribution.md` | the channels: APT repository, TUR, F-Droid app, upstream link, and what each one still needs |
| `docs/upstream-issue-1688.md` | snapshot of the reported upstream bug that the shim works around |

## Android setup app

The F-Droid companion app, `freebuff-termux-setup` (0.3.2), lives in `android/`. It
draws the shared framework's Overview, Setup, Tools, Help and About destinations
behind a hamburger menu; Setup holds the maintenance actions and the full
readiness card, Tools holds diagnostics, and About plus the menu footer show the
packaged app version. On Termux, build it with:

```bash
tools/termux-build.sh assembleDebug assembleDebugAndroidTest
```

The script finds `$HOME/android-sdk`, exports `ANDROID_HOME`, and uses Termux's
`aapt2` because the Maven one is glibc. See
[docs/termux-build.md](docs/termux-build.md) for the direct-Gradle path and the
version catalog. The toolchain (AGP 9.5.2 on Gradle 9.9.2) also builds through a
local `fdroid build`; [docs/fdroid-verification.md](docs/fdroid-verification.md)
records the command, the versions and what F-Droid's own buildserver still has
to confirm.

### Pull-request checks

`.github/workflows/android.yml` runs on every pull request. Two checks appear
on the PR:

- **`build debug apk`** compiles `assembleDebug` and
  `assembleDebugAndroidTest` on `ubuntu-24.04` and uploads the APKs.
- **`F-Droid metadata`** runs `test/android-test.sh` and
  `test/fdroid-metadata-test.sh`. It needs no Android SDK, device or network:
  it checks that the recipe filename matches `applicationId`, that
  `versionName`/`versionCode` match the catalog and the fastlane changelog
  exists, that `AutoName`, `app_name` and the fastlane title agree, that the
  recipe parses as YAML with the expected `Builds` fields, and that
  `Builds.commit` is a full hash reachable from `origin/main` on `main` and
  tags. On a pull request an unmerged commit is a warning, because the commit
  the recipe names cannot be on `main` before the PR merges. The script parses
  YAML with PyYAML when installed, otherwise with Ruby's Psych or `yq`.

There is deliberately no `paths:` filter on `pull_request`: a workflow skipped
by a path filter reports no check at all, so a docs-only PR would wait forever
for a required check that never starts. The `Termux smoke build` stays on push
and manual dispatch; the self-hosted phone runner is not shared with PRs.

Branch protection should require **`build debug apk`** and **`F-Droid
metadata`**. Do not require `Termux smoke build`, which never runs on a PR.

### Emulator coverage

`.github/workflows/emulator-e2e.yml` runs on every push to `main` and on demand.
It boots a fresh API 35 `google_apis` `x86_64` AVD, installs the debuggable
Termux universal APK, enables `allow-external-apps=true` through `run-as`,
installs the app and androidTest APKs, and runs `test/android-e2e.py`.  The
x86_64 `freebuff-native` check is required on push: before the AVD starts, the
host resolves the current freebuff version and `linux-x64` checksum from the npm
metadata, downloads the published x86_64 glibc index and its 41-package closure
(~81 MB), the Termux ripgrep/pcre2 packages (~2.4 MB), and the freebuff archive
(~52 MB).  Every `.deb` is checked against its index SHA-256 and the archive
against the npm checksum.  The payloads live in
`~/.cache/freebuff-native-payload`; `actions/cache@v6` keys the entry by both
index hashes, the freebuff version, the latest `freebuff-native` release and the
runner OS/arch, so only a miss downloads them.  A default `workflow_dispatch`
may skip the check; `native_check=true` requires it too.

The cache is pushed into Termux's `$PREFIX/tmp/freebuff-native` and the install
runs with `FREEBUFF_GLIBC_METHOD=dpkg` and `FREEBUFF_RELEASE_CACHE_ONLY=1`, so
the device downloads neither the index, the closure debs, the ripgrep packages
nor the freebuff archive.  The release archive has no ripgrep, so the host also
caches Termux's `ripgrep` and `pcre2` debs and the device installs them with
`dpkg` before `--download`; `pkg` never runs on this path.  The AVD starts with
`-qemu -cpu max`, because the Bun standalone executable in freebuff 0.2.38 uses
AVX2/BMI2 and the emulator's default CPU model exposes only AVX, which made
`freebuff --version` die with SIGILL.  Android's app seccomp policy traps
`statx` with `SECCOMP_RET_TRAP`; Bun 1.3.x calls it directly, so the app's
`freebuff --version` died with SIGSYS (exit 159) while the same command under
`adb shell` worked.  The job builds `shim/freebuff-spawn-shim.c` on the host,
installs it before `--download` (the installer keeps a present shim), and the
shim's `SIGSYS` handler returns `ENOSYS` for `SYS_SECCOMP` traps so Bun's
fallback path runs.  The x86_64 policy also traps the legacy path calls glibc
and Bun still issue (`access`, `mkdir`, `stat`, ...).  `access` is special: the
glibc loader calls it before any `LD_PRELOAD` constructor runs, so the job
rewrites the loader's pinned `__access` site to `faccessat` after checking the
published SHA-256, and the shim rewrites the remaining trapped calls to their
`*at` equivalents.  aarch64 uses those calls already and is untouched.  The
app-like `freebuff --version` is part of the gate: the remote install reproduces
the app's `PATH` and seccomp context, and a nonzero result fails the native step
before the UI suite.  The step must end with
`NATIVE INSTALL COMPLETE` *and* `freebuff-native --check` exit 0; only then does
`native-check.txt` say
`status=complete` and `reason=freebuff-native --check exited 0`, with the
native-step seconds and payload cache state.  A required timeout, a missing
marker or payload, an index hash mismatch or a failed `dpkg -i` fails the job
with the failing stage/package and keeps `native-install.txt` for diagnosis.  A
skip is accepted only when the workflow or `--skip-native-check` explicitly
selected it; it is recorded as `status=skipped`, never as a pass.  The native
step targets <=240 s cold and <=60 s warm with the cache.

The run is recorded with screenstream: the MP4, `run.json`, the UI
event/snapshot files and one frame per test are kept in
`out/emulator/screenstream` and uploaded with the rest of the evidence.  The
suite includes `SetupFlowTest`, which drives the Overview/Setup/Tools/Help
pages, the consent screen, the About/version block and a real `--check` that
renders the merged Result card.  The shared framework's own instrumentation
covers the result terminal's accessibility rows, copy-all and the absence of an
editor.  The test runner connects UiAutomation without
suppressing screenstream's accessibility recorder; each mark names its clock
(`ui_marker`, or `device_elapsed` when the control call failed and the test
process's clock stood in), and a failed mark carries the raw reply or exception.

This is **x86_64 compatibility coverage, not the verified target.** A missing
emulator, a missing Termux, a failed, timed-out or incomplete native install or
a `test/android-e2e.py` exit 77 fails the job; a skip is never green.  Logs,
instrumentation output, the recording and its per-test frames are uploaded on
every run, and the job summary links the artifact and the native status.

The release gate remains the self-hosted exact-device **aarch64** run on the
Blackview XPLORE 2 (Dimensity 8300, DokeOS), and it remains the native gate.  An
SDK emulator cannot reproduce arm64, the vendor runtime or OEM power behaviour,
so this job extends coverage; it does not replace that device.  The temporary
x86_64 opt-in guard (#79) is closed: the check is required on push again.

### Termux smoke gate

The Ubuntu job cannot exercise Termux's bionic `aapt2` or the on-device Gradle
daemon, so `android.yml` also has a `Termux smoke build` job that runs
`tools/termux-build.sh` on a self-hosted phone runner.

GitHub runners are scoped to one repository for a user account, so this repo has
its own registration — `xplore2-termux-freebuff`, labels
`self-hosted,Linux,ARM64,termux,android-arm64` — alongside the
`opencode-termux-setup` runner on the same phone. The job is opt-in: it runs only
when the repository variable `TERMUX_RUNNER_ENABLED` is `true` and the runner is
online. While the variable is unset the job is skipped, so it cannot claim a
Termux build passed, and a job that does run fails closed: an unusable SDK makes
`tools/termux-build.sh` exit non-zero and the job red.

The runner execs under proot because its .NET host cannot enumerate `/data/data`;
`docs/termux-build.md` and the `opencode-termux-setup` runner notes record that.

```bash
bash ci/emulator-e2e.sh --preflight   # fail-closed check for an attached emulator
bash ci/native-preseed.sh materialize # optional: pre-seed the ~135 MB payloads
bash ci/emulator-e2e.sh               # full run against an already-booted AVD
```

A full run materializes the payload cache on the host when it is missing; the
workflow restores the same directory from `actions/cache@v6` before booting the
AVD.

## Why it does not just run

The npm package is a launcher that unpacks a ~136 MB standalone Bun executable,
and that executable is **glibc**-linked (`/lib/ld-linux-aarch64.so.1`). Termux is
bionic and has no such loader, so `execve()` fails with `ENOENT` — which looks
like a missing binary but is really a missing interpreter.

The fix is to start the binary *through* a glibc loader that Termux does provide.
The binary is never modified: `patchelf`-ing its `PT_INTERP` makes the Bun
standalone executable segfault on every launch.

## Usage

```bash
./freebuff-native-termux.sh --check      # report status, change nothing
./freebuff-native-termux.sh --dry-run    # print the plan
./freebuff-native-termux.sh --download   # fetch the current release (needs network)
./freebuff-native-termux.sh              # install or repair from a local copy
./freebuff-native-termux.sh --from DIR   # import binary/credentials from DIR
```

`--download` resolves the current version through the npm metadata, verifies the
archive against its published sha256, and installs `freebuff` and
`tree-sitter.wasm` (the archive has no ripgrep, so the native `ripgrep` package
is installed if neither `~/.config/manicode/rg` nor `$PREFIX/bin/rg` exists).
`--from` remains the offline path; a plain install and `--from` also import
credentials, while `--download` deliberately leaves an old proot rootfs alone.

A pre-seeded CI install can set `FREEBUFF_RELEASE_METADATA_FILE` to a metadata
file with the npm shape and `FREEBUFF_RELEASE_CACHE_ONLY=1`; the installer then
reads the host-resolved version/checksum and the cached archive without touching
npm.  The default `--download` behavior is unchanged: without those variables it
resolves the current release and verifies its checksum.

Re-running is the way to repair an install: each step detects what is already in
place, so a second run reports `0 change(s) applied`. A cached release archive is
re-used while its checksum still matches.

### Install from the APT repository

The repository carries the same package for aarch64 and x86_64, plus updates
through `pkg`. The one-time setup installs `freebuff-repo`, which adds the
source and its signing key:

```bash
curl -fsSL https://mbanucu.github.io/freebuff-native-termux/install.sh | bash
pkg install freebuff-native
freebuff-native --download      # first run: glibc + the release
freebuff
```

If you prefer to read the setup first, download
[`freebuff-repo_all.deb`](https://mbanucu.github.io/freebuff-native-termux/freebuff-repo_all.deb)
and run `pkg install ./freebuff-repo_all.deb`, then `pkg update`. The repository
root is <https://mbanucu.github.io/freebuff-native-termux/>.

### Install from the `.deb`

Prebuilt packages for aarch64 and x86_64 are attached to the
[native releases](https://github.com/MBanucu/freebuff-native-termux/releases?q=v)
and served by the APT repository above. To build one locally:

```bash
bash packaging/termux/build-deb.sh
pkg install ./dist/freebuff-native_<version>_aarch64.deb   # or the x86_64 package
freebuff-native --download                                 # first run: glibc + release
freebuff
```

The package is about 20 KB — installer modules, shim source and a prebuilt shim
object, no 136 MB binary. Its `postinst` finishes setup on its own when the glibc
runtime is already present; on a first install dpkg's lock prevents installing
packages from a maintainer script, so it prints the one command to run instead.
`dpkg -r` removes the wrapper and shim but keeps `~/.config/manicode` (binary,
credentials, projects); `dpkg -P` also removes the binary and `tree-sitter.wasm`.

## Tests

```bash
bash test/installer-test.sh   # installer: fake Termux prefix, no device needed
bash test/host-runtime-test.sh  # x86_64 host: real release + glibc index + loader
bash test/shim-test.sh        # shim: compiles it with the host cc
bash test/package-test.sh     # .deb: builds and inspects a package, no root
bash test/repo-test.sh        # apt repo: indexes, Release, signing, freebuff-repo
bash test/tur-test.sh         # TUR recipe: its install step, in a throwaway prefix
bash test/android-test.sh     # Android: manifest, resources, F-Droid metadata
bash test/fdroid-metadata-test.sh  # F-Droid recipe: id, versions, names, YAML, commit
python3 test/test_emulator_e2e.py  # emulator wrapper: fake adb, exit-77 handling
python3 test/test_android_e2e_stalls.py  # e2e helper: bounded adb, stall evidence
python3 test/android-e2e.py   # Android, on a device: records and drives the app
bash ci/emulator-e2e.sh --preflight  # hosted-emulator preflight, no AVD booted
```

`test/android-e2e.py` exits 77 when it has no device, no Termux or no APKs. That
is convenient by hand and wrong in post-merge CI: `ci/emulator-e2e.sh` passes
`--require-device` and still treats a 77 as a failure, and the deviceless tests
exercise both halves of that rule.  Recording needs `screenstream-client==0.6.2`
(`pip install`) and the matching APK (`SCREENSTREAM_APK`); the script refuses to
fall back to stills when the recorder is unavailable.  Every adb call is
bounded: an install gets 300 s (`--install-timeout` lowers it), a shell command
60 s and `am instrument` 600 s.  A stalled install writes `screen.png`,
`ui.xml` and `window.txt` into the run directory, answers Play Protect's
"Don't send" by its text and retries that install once.

Each installer test builds a throwaway prefix under `mktemp -d` with a stub
glibc loader that asserts the binary it was handed exists, so the suite
exercises the real installer — shim build, wrapper generation, idempotency,
`--check`, `--dry-run`, `.bak` behaviour, and the `--download` flow against a
fake release server — without touching a device or downloading 400 MB.

The host runtime test is the non-emulator x86_64 proof: it resolves the
published freebuff version and checksum, fetches the same `Packages.gz` index
the installer uses, resolves the full closure with the installer helpers,
verifies every deb, extracts them with `dpkg-deb -x` and starts the real binary
through the extracted loader. It caches only the archive, index and debs under
`FREEBUFF_HOST_CACHE`; `--require-cache` makes any large download a failure.
The GitHub workflow runs it on every `main` push and on installer-path PRs.

The package test builds a `.deb` for a throwaway prefix and checks the control
metadata, the payload paths, that the packed shim is an ELF object, and that the
maintainer scripts parse.

The shim suite compiles `shim/freebuff-spawn-shim.c` plus a launcher and a fake
loader, preloads the shim, and checks the argv rewrite, the pass-through for
ordinary execs, `posix_spawn`, that children never inherit `LD_PRELOAD`, and
that a `SECCOMP_RET_TRAP` filter on `statx`/`pidfd_open` is turned into
`ENOSYS` instead of killing the process.

## The loader bug, and the shim that fixes it

Starting the binary *through* the loader makes `process.execPath` the loader
(`$PREFIX/glibc/lib/ld-linux-aarch64.so.1`), and freebuff re-execs itself for
its terminal-command broker with that path. The child became
`ld.so --terminal-command-broker`, died before writing its protocol file, and
every command failed with `terminal command broker protocol response was
missing`. `dirname(process.execPath)` also pointed the `rg` lookup at
`$PREFIX/glibc/lib/rg`. Reported upstream as
[CodebuffAI/freebuff#1688](https://github.com/CodebuffAI/freebuff/issues/1688);
the snapshot is in `docs/upstream-issue-1688.md`.

The installer compiles `shim/freebuff-spawn-shim.c` to
`~/.config/manicode/freebuff-spawn-shim.so` and the wrapper preloads it. It
rewrites exactly that one exec into
`ld.so --library-path … ~/.config/manicode/freebuff --terminal-command-broker`
and strips `LD_PRELOAD` from every child, so bionic `sh`, `git` and `rg` still
run. The wrapper also exports `CODEBUFF_RG_PATH`, which covers code search.

On Android the same shim also bridges the app's seccomp policy. Bun 1.3.x calls
`statx` (and a few newer syscalls) directly; Android answers those with
`SECCOMP_RET_TRAP`, which is fatal when the call site blocks `SIGSYS`, so Bun's
`ENOSYS` fallbacks never run and `freebuff --version` exited 159 from the app
while succeeding under `adb shell`. The shim installs a handler that writes
`-ENOSYS` to the syscall return register only for `SYS_SECCOMP`; any other
`SIGSYS` stays fatal. A host test proves the trap conversion with a
`SECCOMP_RET_TRAP` filter, and `freebuff 0.2.38 --version` runs through the
loader under the same filter.

The x86_64 app policy is stricter than aarch64: it also traps the legacy
`access`, `mkdir`, `stat`, `unlink`, `rename` and related path syscalls. The
shim rewrites those to `faccessat`, `mkdirat`, `newfstatat`, `unlinkat`,
`renameat`, and so on in the signal frame, so the kernel re-executes the call.
One call cannot be fixed from the shim: Termux's glibc loader checks
`/etc/ld.so.preload` with `access(2)` before it maps any `LD_PRELOAD` object.
The e2e therefore patches that one 24-byte `__access` site in the pinned glibc
2.44 loader to `faccessat` (offset `0x274d0`) after verifying both the published
and patched SHA-256; a different loader fails closed. `freebuff` itself,
aarch64, and the release gate are unchanged.

- Shell, git and code search work natively now. Verified by driving the broker
  entry by hand (protocol file `{"ok":true,"exitCode":0}`) and by
  `test/shim-test.sh`.
- Building the shim needs a compiler that can emit a glibc object (on Termux,
  `clang`). Without one the installer warns and the CLI still runs, but the
  shell tools stay broken.
- It is a workaround pinned to the current broker spawn. The upstream fix —
  resolving the bundle independently of `process.execPath` — remains the real
  one.

## Caveats

- Measured from a plain Termux shell, `freebuff --version` is ~640 ms native vs
  ~3.1 s through `proot-distro login debian` (≈4.8×). Launch is still dominated
  by mapping the 136 MB binary. See section 6 of [docs/investigation.md](docs/investigation.md).
- `aarch64` is the verified target. The `x86_64` path is implemented and tested in
  CI; the post-merge emulator job requires a complete native check from a
  host-pre-seeded cache, and fails the job on a timeout or missing marker. It is
  compatibility coverage, not the release gate.

## License

GPL-3.0-or-later — see [LICENSE](LICENSE). The Freebuff binary is Apache-2.0
and is not redistributed here; `--download` fetches it from its official
release.
