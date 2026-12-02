# F-Droid build verification: AGP 9.5.2 / Gradle 9.9.2 / Build Tools 36.0.0

Verified on 2026-11-29 against
`MBanucu/freebuff-native-termux@08d0498e51e25cf5b7736bef53a80f22f10fb61c`
(`origin/main`, the merge of #24). This is the evidence for issue #5.

## Scope after the Termux library dependency (issue #7)

This document describes commit `08d0498…`, before the setup app consumed
`io.github.mbanucu:termux-run-command:0.1.0`,
`io.github.mbanucu:termux-result:0.1.0` and
`io.github.mbanucu:android-accessible-terminal:0.3.0` from Maven Central.
Adding those artifacts changes the build inputs, the dependency graph and the
APK bytes, so **the sha256 below is not a claim about the current tree**: it
needs re-measuring after #7 and #28 land, and a future `android-v*` listing must
record a fresh hash for the tree it builds. Everything else here — the
toolchain, the SDK provisioning, the `gradlew-fdroid` caveat — still describes
the same build recipe and is unchanged by the dependencies.

## Verdict

A local `fdroid build` of the app passed, three times, with byte-identical
output:

- AGP **9.5.2** (resolved from `android/gradle/libs.versions.toml`),
- Gradle **9.9.2** (the wrapper distribution, checked against F-Droid's Gradle
  transparency log),
- Android SDK Build Tools **36.0.0** and `platforms;android-35`, installed by
  the recipe's `prebuild` command on an otherwise empty SDK,
- `compileSdk 35`, `minSdk 24`, `targetSdk 35`, version `0.1.0` (`versionCode 1`),
- unsigned APK sha256
  `717927589eda50ec4faacf632a3c95bc51ab6ff34e25b5455cf6a18b28c5c205`.

The F-Droid buildserver VM itself was **not** run. The one thing this document
cannot prove is that the image F-Droid provisions on the day of the listing has
a `gradlew-fdroid` new enough for Gradle 9.9.2 (see
[What only F-Droid's buildserver can do](#what-only-f-droids-buildserver-can-do)).

## Environment

| part | version / path |
| --- | --- |
| fdroidserver | `2.4.6` from PyPI, in a throwaway venv at `/tmp/opencode/fdroid-venv` |
| fdroidserver `sdkmanager` | `20.0` (the F-Droid one, not Google's `cmdline-tools`) |
| Python | `3.13.18` |
| JDK | OpenJDK `17.0.20.1` (`/nix/store/722r86q5nvvbnfg5krxc9ndraijk21mp-openjdk-17.0.20.1+1`) |
| Android SDK | `/tmp/opencode/sdk-native`; also a clean `/tmp/opencode/sdk-fdroid-fresh` for the `prebuild` test |
| build-tools | `36.0.0` (`35.0.0` was also present in the pre-filled SDK and was not used) |
| `gpgv` | gnupg 2.4.9 from the Nix store, needed by fdroidserver's `sdkmanager` to verify the transparency log |
| Host | NixOS, x86_64, no root, no Vagrant, no VirtualBox, Docker present but not used |

## Scratch fdroiddata repository

The real metadata was copied to `/tmp/opencode/fdroid-try/metadata/` and only
two fields were changed **in the scratch copy**:

```diff
-Repo: https://github.com/MBanucu/freebuff-native-termux.git
+Repo: file:///tmp/opencode/fbt-main.git
-    commit: 7302e11137820ff571a643fde79159f25d32fd3b
+    commit: 08d0498e51e25cf5b7736bef53a80f22f10fb61c
```

`/tmp/opencode/fbt-main.git` is a bare mirror whose `main` is the merged commit.
The repository's own
`fdroiddata/io.github.mbanucu.freebuffnative.yml` was **not** modified: at that
point it described the 0.1.0 listing at `android-v0.1.0`, and the local build
did not prove that entry wrong.

## Commands and results

| command | exit | result |
| --- | --- | --- |
| `pip install fdroidserver` | 0 | installed `fdroidserver 2.4.6` |
| `fdroid init` (scratch repo) | 1 | failed at `keytool` before the JDK was on `PATH`; a repo key was then generated with `keytool -genkey …` |
| `sdkmanager 'platforms;android-35' 'build-tools;36.0.0'` (empty SDK) | 0 | downloaded and installed both packages (see below) |
| `fdroid build --verbose io.github.mbanucu.freebuffnative` | 0 | `1 build succeeded`; unsigned APK at `unsigned/io.github.mbanucu.freebuffnative_1.apk` |
| same, second run | 0 | identical sha256 |
| same, against the SDK built only by `prebuild` | 0 | identical sha256 |
| `gradlew-fdroid :app:buildEnvironment` | 0 | `com.android.tools.build:gradle:9.5.2` |
| `gradlew-fdroid -I printbt.gradle help` | 0 | `buildTools=36.0.0 compileSdk=android-35` |
| `aapt2 dump badging unsigned/…apk` | 0 | `versionCode='1' versionName='0.1.0' … compileSdkVersion='35'`, `minSdkVersion:'24'`, `targetSdkVersion:'35'` |
| `tools/termux-build.sh --offline assembleDebug assembleDebugAndroidTest` | 0 | `BUILD SUCCESSFUL in 1m 29s`, 63 tasks |
| `bash test/android-test.sh` | 0 | `79 passed, 0 failed` |
| `python3 test/android-check.py` | 0 | all checks `ok` |

`fdroid build` exits 0 even when its log says `1 build failed`; the verdict here
comes from the `1 build succeeded` line and the APK, not from the exit status.
There is no `test/android-check.sh` in this repository; the checks live in
`test/android-check.py` and are wrapped by `test/android-test.sh`.

## Build Tools 36.0.0 really comes from `prebuild`

`fdroidserver`'s `sdkmanager` is the F-Droid one. It reads
`https://f-droid.github.io/android-sdk-transparency-log/signed/checksums.json`,
verifies the signature with `gpgv`, and downloads from `dl.google.com`. Run
against a completely empty SDK, the recipe's exact `prebuild` line produced:

```text
$ ANDROID_HOME=/tmp/opencode/sdk-fdroid-fresh \
    sdkmanager 'platforms;android-35' 'build-tools;36.0.0'
Downloading https://dl.google.com/android/repository/platform-35_r02.zip into …/platform-35_r02.zip
Unzipping to /tmp/.sdkmanager-…
Installing into /tmp/opencode/sdk-fdroid-fresh/platforms/android-35
Downloading https://dl.google.com/android/repository/build-tools_r36_linux.zip into …/build-tools_r36_linux.zip
Unzipping to /tmp/.sdkmanager-…
Installing into /tmp/opencode/sdk-fdroid-fresh/build-tools/36.0.0
```

`build-tools/36.0.0/source.properties` then says `Pkg.Revision=36.0.0`. The
subsequent `fdroid build` used
`/tmp/opencode/sdk-fdroid-fresh/build-tools/36.0.0/apksigner` and produced the
same APK hash as the pre-filled SDK.

## What the `fdroid build` log shows

```text
Running 'prebuild' commands in build/io.github.mbanucu.freebuffnative/android
> bash -e -u -o pipefail -x -c -- sdkmanager 'platforms;android-35' 'build-tools;36.0.0'
Cleaning Gradle project...
Found 9.9.2 via distributionUrl
Running /home/michi/.cache/fdroidserver/versions/9.9.2/bin/gradle clean
BUILD SUCCESSFUL
Building Gradle project...
Found 9.9.2 via distributionUrl
Running /home/michi/.cache/fdroidserver/versions/9.9.2/bin/gradle assembleRelease
BUILD SUCCESSFUL in 2m 17s
43 actionable tasks: 43 executed
Successfully built version 0.1.0 of io.github.mbanucu.freebuffnative from 08d0498e51e25cf5b7736bef53a80f22f10fb61c
```

The source scan, source tarball and APK checks also ran; there was no
non-free-binary or manifest finding. This is an **unsigned** build:
`fdroid build` writes `unsigned/`, and F-Droid signs when it publishes the
repository, not during the build.

## Host workarounds, not project changes

These were needed to run fdroidserver on this host. None of them changes the
repository, and the first one is the reason the buildserver question below
matters:

1. **The PyPI wheel ships a stale `gradlew-fdroid`.** `fdroidserver 2.4.6`
   installs no `gradlew-fdroid` from the wheel, and the copy in its source
   distribution has a hard-coded checksum table that stops at Gradle **8.14.2**.
   The first run therefore stopped with:

   ```text
   Found 9.9.2 via distributionUrl
   No hash for gradle version 9.9.2! Exiting...
   ```

   It was replaced with the current standalone
   <https://gitlab.com/fdroid/gradlew-fdroid> (`ac23ffb`). That version fetches
   checksums from F-Droid's Gradle transparency log instead of a fixed table,
   found `gradle-9.9.2-bin.zip` with the same sha256 as the wrapper
   (`971fcd7150ca4ba04852c0b2ca0d2d0ab9468e14b03473eab19528809914c76b`), and
   proceeded. fdroidserver's buildserver provisioning pulls this standalone
   project (`.gitlab-ci.yml`, `git -C $home_vagrant/gradlew-fdroid pull`).
2. **NixOS has no `/bin/bash`.** The old bash `gradlew-fdroid` needed its
   shebang changed; the standalone replacement is Python and does not.
3. **A fresh scratch data repo needs a git history.** On a first build the
   build directory does not exist yet, and fdroidserver falls back to the
   timestamp of `metadata/<appid>.yml` in the data repo for
   `SOURCE_DATE_EPOCH`. An uninitialised scratch directory makes that fallback
   return `None` and `fdroid build` aborts with `TypeError: str expected, not
   NoneType`. `git init` plus one commit fixed it. Real fdroiddata is a git
   clone, so this is only a scratch-layout issue.
4. `--local` no longer exists in fdroidserver 2.4.6; local is the default and
   `--server` is opt-in.

## Reproducibility

Three independent runs produced the same file:

| run | SDK | sha256 of `app-release-unsigned.apk` |
| --- | --- | --- |
| 1 | pre-filled `sdk-native` | `717927589eda50ec4faacf632a3c95bc51ab6ff34e25b5455cf6a18b28c5c205` |
| 2 | pre-filled `sdk-native`, clean tree | `717927589eda50ec4faacf632a3c95bc51ab6ff34e25b5455cf6a18b28c5c205` |
| 3 | `sdk-fdroid-fresh`, populated only by `prebuild` | `717927589eda50ec4faacf632a3c95bc51ab6ff34e25b5455cf6a18b28c5c205` |

The APK entries are timestamped `01-01-1981 01:01`, the reproducible-builds
convention; the `SOURCE_DATE_EPOCH` comes from the commit date, so the same
commit and toolchain give the same bytes. `fdroid apidiff` was not used: it
compares two release versions, and this is the only 0.1.0 build.

### Reproducible release APK in CI (issue #58)

The runs above predate two app-side switches that make plain `assembleRelease`
reproducible. `android/app/build.gradle.kts` now sets:

- `dependenciesInfo { includeInApk = false; includeInBundle = false }` — AGP
  otherwise embeds a dependency metadata blob that carries the absolute build
  path.
- `buildFeatures { buildConfig = false }` — AGP otherwise generates
  `BuildConfig.java` from the build environment, and the app reads none of it.

The `reproducible release build` job in `.github/workflows/android.yml` runs on
pushes and manual dispatch, not pull requests. It waits for `build debug apk`
(`needs: [metadata, build]`). Both jobs configure
`gradle/actions/setup-gradle@v6` with the same `workflow-job-context: android`
and `GRADLE_BUILD_ACTION_CACHE_KEY_JOB: android` cache-key scope, so the release
job restores the Gradle User Home cache the debug build wrote for the same
commit, including the dependencies it resolved. When that shared cache is
writable (the default on main), the release job does not ask Maven Central again
for the same commit. This is a cache handoff, not an offline build: the first
cache population and a cache miss still need the network.

The job builds
`./gradlew --no-daemon --no-build-cache --rerun-tasks clean assembleRelease`
twice, copies the APK after each run, prints both SHA-256 values and compares
them with `cmp`; a mismatch fails with
`::error::release build is not reproducible`. Each build is attempted up to
eight times, with repository-level retry inside Gradle
(`-Dorg.gradle.internal.repository.max.retries=8`,
`-Dorg.gradle.internal.repository.initial.backoff=15000`) and an outer
exponential backoff of 25 s doubling to a 5-minute cap. That covers transient
Maven Central 429 responses and dependency-resolution failures without adding a
third-party mirror. The **unsigned** release APK is compared because the debug
APK carries a per-machine debug signature, so its bytes cannot match across
machines.

Run the same check locally from `android/`:

```bash
./gradlew --no-daemon --no-build-cache --rerun-tasks clean assembleRelease
cp app/build/outputs/apk/release/app-release-unsigned.apk /tmp/first.apk
sha256sum /tmp/first.apk

./gradlew --no-daemon --no-build-cache --rerun-tasks clean assembleRelease
cp app/build/outputs/apk/release/app-release-unsigned.apk /tmp/second.apk
sha256sum /tmp/second.apk

cmp /tmp/first.apk /tmp/second.apk &&
  echo "reproducible: both builds are byte-identical"
```

This is the app-side half of MBanucu/opencode-termux-setup#70. The hashes in
the table above were measured before these switches and will not match a build
of the current tree.

## What only F-Droid's buildserver can do

`fdroid build` runs on this x86_64 host, not inside F-Droid's Debian VM. What is
still unverified:

- The actual buildserver image: its `fdroidserver` commit, its provisioned
  `gradlew-fdroid`, its JDK and its SDK state. The stand-in here is fdroidserver
  2.4.6 plus the current standalone `gradlew-fdroid`; **a stock 2.4.6 cannot run
  Gradle 9.9.2 at all**, so the image must carry the newer wrapper for the
  listing to succeed.
- Signing with F-Droid's repository key and publishing the signed APK.
- The fdroid/fdroiddata review. The 0.2.0 app was tagged `android-v0.2.0` at
  `35666ef` and submitted as
  [!60082](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60082) on
  `add-io-github-mbanucu-freebuffnative` with a green pipeline. The maintainer
  closed that merge request under the three-month maintenance policy, so it is
  not being resubmitted. The 0.3.0 app is tagged `android-v0.3.0` at
  `db4f599882a3371aa178f493800e36e0a1edc666` and published as a GitHub
  release; its signed APK SHA-256 is
  `17581f0c12eeb260459565dfbce03ccd2353e4bfd81ec8722cf24ddfea55ebbe`, with the
  `android` and `test` gates green in runs
  [46955492602](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46955492602)
  and [46955492718](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46955492718).
  The first merge request, !58019, passed its pipeline but was closed by
  `linsui` on 2026-11-19 without merging. Its notes are not public without a
  GitLab token, so the reason is not recorded here. It is the closed
  predecessor.

`fdroid build --server` was not attempted: this host has no buildserver
configured, no Vagrant, and no server SSH key, and inventing one is out of
scope. That is the exact blocker for a buildserver run from here, not a property
of the app.

## Continuous metadata check

The repository checks the recipe on every pull request and, strictly, on
pushes to `main` and tags. `.github/workflows/android.yml` runs `F-Droid
metadata` next to `build debug apk`. The metadata job runs
`test/android-test.sh` and `test/fdroid-metadata-test.sh`; it needs no Android
SDK, device or network. It checks the recipe filename against `applicationId`,
the version and changelog parity, the `AutoName`/`app_name`/fastlane title
parity, the recipe as YAML and the expected `Builds` fields, and that
`Builds.commit` is a full hash reachable from `origin/main` on `main` and tags.
A not-yet-merged commit is a warning on a pull request, because the commit the
recipe names cannot be on `main` before the PR merges. Run the same check
locally with:

```bash
bash test/fdroid-metadata-test.sh
```

## Reproduce

```bash
export JAVA_HOME=/nix/store/722r86q5nvvbnfg5krxc9ndraijk21mp-openjdk-17.0.20.1+1
export ANDROID_HOME=/tmp/opencode/sdk-fdroid-fresh
export PATH=$JAVA_HOME/bin:/tmp/opencode/fdroid-venv/bin:$PATH

sdkmanager 'platforms;android-35' 'build-tools;36.0.0'
cd /tmp/opencode/fdroid-try
fdroid build --verbose io.github.mbanucu.freebuffnative
sha256sum unsigned/io.github.mbanucu.freebuffnative_1.apk
```

The project's own checks, on the same merged commit:

```bash
export ANDROID_HOME=/tmp/opencode/sdk-native
tools/termux-build.sh --offline assembleDebug assembleDebugAndroidTest
bash test/android-test.sh
bash test/fdroid-metadata-test.sh
python3 test/android-check.py
```
