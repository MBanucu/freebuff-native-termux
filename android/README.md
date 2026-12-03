# freebuff-termux-setup for Android

A setup companion for the Termux package. F-Droid only carries APKs, so this is
the only shape an F-Droid listing can take: a small app that
detects Termux, explains the download, asks for consent, and hands one command
to Termux through `RUN_COMMAND`.

**Status: builds and runs; 0.3.3 is the current app version.** CI compiles the
APK and the test APK; the instrumentation test has run on an aarch64 device
against a real Termux, and the screenshots in `fastlane/` come from that run.
Post-merge CI also runs the Overview/Setup/menu, consent, About-version, check
result and denied-permission tests on an API 35 x86_64 emulator and attempts
the native install check there.
The 0.2.0 app was tagged `android-v0.2.0` at `35666ef` and submitted to F-Droid
as [!60082](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60082) with a
green pipeline; the maintainer closed that merge request under the three-month
maintenance policy, so it is not being resubmitted. The 0.3.0 app was tagged
`android-v0.3.0` at `db4f599882a3371aa178f493800e36e0a1edc666` and
[published](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.0);
the signed APK SHA-256 is
`17581f0c12eeb260459565dfbce03ccd2353e4bfd81ec8722cf24ddfea55ebbe`, and the
`android` and `test` gates are green in runs
[46955492602](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46955492602)
and [46955492718](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46955492718).
The 0.3.1 app was tagged `android-v0.3.1` at
`eb6ab522968cfb710ed92db9d897703daea486e7` and
[published](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.1);
the signed APK `freebuff-termux-setup-0.3.1.apk` has SHA-256
`5743d5ba99e9b1ec91ec6e2c302f2e3bf50199c724eacab153c46d28f9e2b439`; the signer
SHA-256 is
`20:17:19:fd:52:88:d5:c4:d4:95:be:08:6a:86:cf:9e:a7:de:ee:b1:04:da:46:45:93:8a:4a:12:f1:9d:b3:e6`,
and the `android` and `test` gates are green in runs
[46998762211](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46998762211)
and [46998761827](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46998761827).
The 0.3.2 app was tagged `android-v0.3.2` at
`2adf370c1acfeb02906a4490e939281f80a3f169` and
[published](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.2);
the signed APK `freebuff-termux-setup-0.3.2.apk` has SHA-256
`f924a5ff04bdc825ea2dac22757ccc51a3116f93ab295bcf8e4eb65cc1003156`; the signer
SHA-256 is
`20:17:19:fd:52:88:d5:c4:d4:95:be:08:6a:86:cf:9e:a7:de:ee:b1:04:da:46:45:93:8a:4a:12:f1:9d:b3:e6`,
and the `android` and `test` gates are green in runs
[47077853277](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47077853277)
and [47077853177](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47077853177).
The 0.3.3 app was tagged `android-v0.3.3` at
`3ff448206bcbc32516008a3268f7f3693823ab41` and
[published](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.3);
the signed APK `freebuff-termux-setup-0.3.3.apk` has SHA-256
`620ee0ec53e9215b37c65f1d8db2fa165f9725081fe02b89ec3a20d31005f79f`; the signer
SHA-256 is
`20:17:19:fd:52:88:d5:c4:d4:95:be:08:6a:86:cf:9e:a7:de:ee:b1:04:da:46:45:93:8a:4a:12:f1:9d:b3:e6`,
and the `android` and `test` gates are green in runs
[47188916065](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47188916065)
and [47188915670](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47188915670).
The 0.3.3 release is published; the recipe's `Builds` entry names the
release-preparation squash `7ff1e11efad2de21b5b0da344a3387446e18cb26`, and the
tag commit only repoints that entry.
A local `fdroid build` of the AGP 9.5.2 / Gradle 9.9.2 line passed
([docs/fdroid-verification.md](../docs/fdroid-verification.md)), but that
measurement predates the Maven Central dependency described below, so it is not
a hash for this tree.

## What it does

- Runs the shared `termux-setup-framework` navigation shell: a hamburger menu
  with Overview, Setup, Tools, Help and About. Overview summarizes Termux
  readiness and the agent status and offers one primary action; Setup carries
  the full readiness card, install/reinstall, check, uninstall and refresh
  (plus grant/open-settings when Termux blocks commands); Tools has
  diagnostics; Help explains every check and action; About and the menu footer
  show the packaged app version, the framework version, and the Freebuff agent
  and capabilities (About renders `versionName · build versionCode`; the footer
  keeps `versionName (versionCode)`).
- Shows the full download budget on the framework's consent page before
  anything runs: the package (~30 KB), the glibc runtime (~400 MB installed),
  the freebuff release (~136 MB) and the sources it comes from.
- Sends this to Termux, only after consent:

  ```bash
  curl -fsSL https://mbanucu.github.io/freebuff-native-termux/install.sh | bash
  pkg install -y freebuff-native
  freebuff-native --download
  ```

- Reports the result of `freebuff-native --check` as one merged Result card
  with the parsed status. A check whose capture is only the sanitized `SETUP_*`
  contract has no raw terminal or copy action; output that adds information
  stays one tap away behind "Show raw output". Install and uninstall results
  keep their read-only terminal and "Copy output".
- Explains Termux's `allow-external-apps` setting in the preflight, including
  the exact line to run inside Termux.

## What it deliberately does not do

- No bundled freebuff, no mirror, no re-hosted binary: the release is fetched
  from GitHub by the installer and verified against its published sha256.
- `INTERNET` is used only for the framework's loopback output socket, which
  carries a running command's output back to the page. No remote host is
  contacted and nothing leaves the device.
- No background services, no accounts, no analytics, no ads. The download is
  performed by Termux.
- No pretending to be a terminal: the real work happens in Termux, where the
  user can see it.

## Build

Versions live in `gradle/libs.versions.toml` (AGP 9.5.2, Gradle wrapper 9.9.2,
compileSdk 35). On Termux, the wrapper resolves the SDK and the bionic aapt2:

```bash
tools/termux-build.sh assembleDebug assembleDebugAndroidTest
```

Without the script, export the SDK yourself (or copy
`local.properties.example` to `local.properties`):

```bash
export ANDROID_HOME="$HOME/android-sdk"
cd android
./gradlew assembleDebug assembleDebugAndroidTest
```

The results are `app-debug.apk` and `app-debug-androidTest.apk`. The shipped app
has two direct runtime dependencies, both pinned in
`gradle/libs.versions.toml`; the framework brings the Termux integration
transitively:

| module | version | purpose |
| --- | --- | --- |
| `io.github.mbanucu:termux-setup-framework` | `0.3.4` | the `SetupAgent` recipe contract, the Overview/Setup/Tools/Help/About navigation shell, the day/night palette, the About version and support block, grouped contextual help, the consent/run/result/uninstall screens, the Termux preflight and transport, the diagnostics dialog, the merged status-only check Result card, and the centred 600dp content column with the drawer menu |
| `io.github.mbanucu:android-accessible-terminal` | `0.3.4` | the read-only result terminal: scrollback, selection copy, accessibility rows, drag-to-scroll history, no IME |

The framework pins and brings `io.github.mbanucu:termux-run-command` and
`io.github.mbanucu:termux-result` (`0.1.0`, MIT), extracted from
[MBanucu/termux-adb-bridge](https://github.com/MBanucu/termux-adb-bridge)
v0.1.0. The terminal view is from
[MBanucu/android-accessible-terminal](https://github.com/MBanucu/android-accessible-terminal)
and is GPL-3.0-or-later; the setup framework is from
[MBanucu/termux-setup-framework](https://github.com/MBanucu/termux-setup-framework)
and is GPL-3.0-or-later. All are published on Maven Central. Everything else is
test-only: JUnit and the AndroidX test runner and UI Automator never enter the
app. See `../docs/termux-build.md` for the toolchain decision and
configuration-cache measurements.

To install on a device:

```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Then, in Termux, enable commands from other apps:

```bash
echo 'allow-external-apps=true' >> ~/.termux/termux.properties
termux-reload-settings
```

## End-to-end test

The test drives the app through accessibility on a real device, so it asserts
what a user would see:

```bash
pip install screenstream-client==0.5.1
# frame extraction from the MP4 uses ffmpeg; install it if it is not present
mkdir -p out
curl -fL -o out/screenstream-0.5.1.apk \
    https://github.com/MBanucu/screenstream/releases/download/v0.5.1/screenstream-0.5.1.apk
export SCREENSTREAM_APK=$PWD/out/screenstream-0.5.1.apk
python3 test/android-e2e.py --apk android/app/build/outputs/apk/debug/app-debug.apk \
    --test-apk android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk \
    --run-dir out/android-e2e \
    --screenshots android/fastlane/metadata/android/en-US/images/phoneScreenshots
```

It installs both APKs, starts a screenstream recording, runs `SetupFlowTest`
(the Overview page and menu navigation to Setup/Tools/Help, the consent page
with its sources and exact command, the About page and menu footer checked
against the app's packaged `versionName`/`versionCode` and the Freebuff agent,
and a real RUN_COMMAND check that renders the merged Result card), then revokes
the permission and runs `DeniedPermissionTest` in a second pass, because
revoking kills the app process and the runner with it. The shared framework's
own instrumentation covers the result terminal and raw-pane behaviour; this
suite stays at the app boundary. Every wait is an accessibility event; the UI
part takes about 20 seconds, while installing the APKs and the recorder
dominates the wall clock.

The run directory holds the evidence: `screen.mp4`, `run.json`,
`screen.frames.csv`, the UI recorder's `index.csv`/`events.ndjson`/snapshots,
and `frames/<test>.png` (the `#` in a test name becomes `_`). The
instrumentation writes a `ui_marker` mark per test, so `run.json` maps
`SetupFlowTest#...` to the reply's `device_ns`; a failed test also gets a
`#failed` mark and frame. The permission dialog is a platform
window, so
`DeniedPermissionTest` dismisses it through screenstream's `ui_sequence back`
and only falls back to `UiDevice.pressBack()` when no recording is active; the
in-app buttons, consent page and assertions stay in UiAutomator.
`--screenshots` remains the compatibility flag for refreshing the fastlane
images; the frames are the run's primary post-run artifact.

### Emulator coverage

`.github/workflows/emulator-e2e.yml` runs the same flow after a merge on an API
35 x86_64 AVD: a debuggable Termux with `allow-external-apps=true`, the x86_64
`freebuff-native` package, and `test/android-e2e.py`. It is
**compatibility coverage, not the release gate**; the exact aarch64 device run
remains the verified target. The job fails on a missing emulator, a missing
Termux or exit 77, and records the native check as a follow-up when the 540 MB
download does not fit its budget. The screenstream run is uploaded as part of
the `emulator-e2e-<run id>` artifact on every run, together with the
fastlane-size screenshots under `screenshots/`.

### Consumer matrix

The framework repository builds this app on every framework pull request. Its
`consumer matrix` job clones this repository at `main` and runs
`assembleDebug`, `assembleDebugAndroidTest`, `assembleRelease` and
`testDebugUnitTest` against the framework checkout through Gradle composite
substitution, so an API break fails there before a release. The same job checks
that the shared `termux-setup-framework` pin agrees with the other app's, that
`MainActivity` extends `SetupActivity`, that no local setup-flow class has
reappeared, and that the F-Droid recipe still names this repository, uses
`subdir: android` and has a `gradle:` build. The device authority here is
`emulator-e2e` on `main` and manual dispatch, with the x86_64 native install
recorded as a follow-up rather than a pass; the real arm64 install remains a
device check. The byte-identical release build also stays in this repository.
See the
[consumer matrix](https://github.com/MBanucu/termux-setup-framework#consumer-matrix)
in the framework README.

## Layout

```
android/
├── app/src/main/AndroidManifest.xml     permissions, Termux query, launcher
├── app/src/main/java/…/MainActivity.java    the SetupActivity host and agent() hook
├── app/src/main/java/…/FreebuffAgent.java   commands, consent, uninstall and capabilities
├── app/src/test/java/…/FreebuffAgentTest.java  device-free recipe validation
├── app/src/androidTest/java/…/SetupFlowTest.java  Overview, menu, consent, check and About
├── app/src/androidTest/java/…/DeniedPermissionTest.java  the denial path on Setup
├── app/src/androidTest/java/…/Navigation.java  opens a destination through the hamburger menu
├── app/src/androidTest/java/…/Scrolling.java  scrolls a shared page before clicking
├── app/src/androidTest/java/…/ScreenstreamRule.java  test marks and ui_sequence
├── app/src/main/res/…                   app name, theme, vector icon
├── fastlane/metadata/android/en-US/     F-Droid listing text and changelog
├── gradle/libs.versions.toml            the only place AGP/SDK/version/test deps live
├── gradle/wrapper/                      Gradle 9.9.2 wrapper, pinned by sha256
├── local.properties.example             SDK location template (local.properties is gitignored)
└── app/build.gradle.kts                 reads the catalog, pinned runtime modules
```

## F-Droid submission checklist

1. ~~Build and run it on a device.~~ Done; `test/android-e2e.py` records the
   flow and its frames with screenstream.
2. ~~Add screenshots.~~ Done — the recording supplies the per-test frames; the
   fastlane stills come from the same run via `--screenshots`, not mock-ups.
3. Tag the release that contains this app and point `Update Check Mode` at tags.
4. Open a merge request against `fdroiddata` with `builds`/`srclibs` for this
   repo, `subdir=android`, and `gradle=yes`.
5. Expect the reviewer to ask why this is an app rather than a one-line script.
   The answer is in "What it does": consent, detection, a status report from the
   installer's own `--check`, and a recovery path when Termux blocks commands —
   none of which a script on a web page can do.
6. Point the reviewer at the precedent: Nix-on-Droid also downloads a runtime
   outside F-Droid, with explicit consent.

## License

GPL-3.0-or-later, same as the rest of the repository. See `../LICENSE`.
