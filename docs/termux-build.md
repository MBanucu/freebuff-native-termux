# Building the Android app on Termux

The setup app in `android/` builds on this phone with the JDK and the Android
SDK that are already installed; the only trap is that Gradle cannot see the SDK
and the Maven `aapt2` is a glibc binary that cannot run on bionic.

## One command

```bash
# From the repository root:
tools/termux-build.sh                       # assembleDebug
tools/termux-build.sh --offline assembleDebug assembleDebugAndroidTest
tools/termux-build.sh --check               # show the resolved SDK/aapt2
```

The script:

1. uses `$ANDROID_HOME`, then `$ANDROID_SDK_ROOT`, then the Termux default
   `$HOME/android-sdk`;
2. exports `ANDROID_HOME` and validates that `platforms/` and `build-tools/`
   exist;
3. passes `-Pandroid.aapt2FromMavenOverride=$PREFIX/bin/aapt2` when the Termux
   aapt2 is available and no override is configured in
   `~/.gradle/gradle.properties`;
4. passes `-Dandroid.home` (AGP's documented system property) and runs
   `android/gradlew` with the arguments you gave, defaulting to
   `assembleDebug`.

The explicit `-Dandroid.home` also survives a Gradle daemon that was started
earlier without `ANDROID_HOME`; Gradle does not refresh a reused daemon's
environment. It never writes `local.properties`, so a clean checkout stays
clean.

## Building without the script

```bash
export ANDROID_HOME="$HOME/android-sdk"
cd android
./gradlew --offline assembleDebug
```

`-Dandroid.home="$HOME/android-sdk"` is an equivalent AGP system property and is
what `tools/termux-build.sh` passes, so a reused daemon cannot hide it.

If neither `ANDROID_HOME`/`ANDROID_SDK_ROOT` nor `sdk.dir` is set, the build now
stops during settings evaluation with one message:

```
Android SDK not found: set ANDROID_HOME, or sdk.dir in android/local.properties.

On Termux, use the documented wrapper (it finds $HOME/android-sdk and
the bionic aapt2 for you):

    tools/termux-build.sh assembleDebug
...
```

For an IDE or a local file, copy `android/local.properties.example` to
`android/local.properties` and set `sdk.dir`. `local.properties` is gitignored.

## Requirements

- JDK 17 or newer (Termux's `openjdk-21`); the app targets Java 17 bytecode and
  AGP 9.5 needs 17 as its floor.
- Android SDK with `platforms/android-35` and `build-tools/36.0.0` (the wrapper
  and CI use the same levels; 36.0.0 is AGP 9.5's floor).
- Network on the first run, or an already populated `~/.gradle` cache for
  `--offline`.

## Toolchain: AGP 9.5.2 / Gradle 9.9.2

The wrapper is Gradle 9.9.2 and the catalog pins AGP 9.5.2, the same pair the
sibling Android projects use. AGP 9.5 requires Gradle 9.6 or newer, JDK 17 or
newer and SDK Build Tools 36.0.0; `compileSdk` stays at 35.

The 8.7.3 / 8.9 line was kept until two things were verified. Both are settled:

- **Build Tools 36.0.0** has been in F-Droid's SDK transparency log since
  2025-03-13 (36.1.0 followed on 2025-09-17, 37.0.0 on 2026-02-27). 34
  fdroiddata recipes already install it, and fdroiddata's `check apk` job
  installs it too, so an `assembleRelease` with AGP 9.5 is not reaching for an
  unvetted SDK component.
- **Gradle 9.9.2** is in the Gradle transparency log since 2026-11-20.
  fdroiddata does not pin a Gradle/AGP pair of its own: the recipe supplies
  `android/gradle/wrapper`, and the wrapper checksum below is what pins the
  distribution. The recipe also installs both SDK components explicitly before
  the build:

  ```yaml
      prebuild:
        - sdkmanager 'platforms;android-35' 'build-tools;36.0.0'
  ```

  so the build does not depend on whatever an image happens to ship.

A scratch copy on this phone ran the pair offline on 2026-11-24 with
`compileSdk 35` and Build Tools 36.0.0 (`BUILD SUCCESSFUL in 1m 16s`). This tree
was verified on 2026-11-29 in a Linux sandbox with JDK 17, platform 35 and
build-tools 36.0.0: `assembleDebug`, `assembleDebugAndroidTest` and `lintDebug`
pass, with no project-owned Gradle 10 or 11 deprecation warnings.

`android.builtInKotlin=false` in `android/gradle.properties` keeps the upgrade
to the toolchain only. AGP 9 otherwise wires its built-in Kotlin support into
every variant: it adds about 636 KB of Kotlin runtime to an APK that contains no
Kotlin, and it changes the androidTest classpath. With the flag off the APK's
dex files contain no `kotlin` package.

The wrapper downloads Gradle 9.9.2 once; after that `--offline` builds work from
the Gradle user home. Two clean `assembleRelease` runs of the same tree are
byte-identical (sha256
`717927589eda50ec4faacf632a3c95bc51ab6ff34e25b5455cf6a18b28c5c205` for
`app-release-unsigned.apk`).

## Wrapper integrity

`android/gradle/wrapper/gradle-wrapper.properties` now pins:

```
distributionUrl=https\://services.gradle.org/distributions/gradle-9.9.2-bin.zip
distributionSha256Sum=971fcd7150ca4ba04852c0b2ca0d2d0ab9468e14b03473eab19528809914c76b
```

That is the checksum published at
<https://services.gradle.org/distributions/gradle-9.9.2-bin.zip.sha256>, and the
wrapper refuses a distribution that does not match. The JAR is the one
`gradle wrapper --gradle-version 9.9.2 --distribution-type bin` writes under
9.9.2 (SHA-256
`621008afc4f5d59357fcf06ffa644dd5aade5e091bdc363742710445f73cdaf8`); the
`gradlew` launchers are unchanged because they only locate the JAR.

CI runs `gradle/actions/wrapper-validation@v6`, and `setup-gradle` has no
`gradle-version` input, so it uses the committed wrapper rather than a
hard-coded version.

## Dependency boundary

All versions are pinned exactly in `android/gradle/libs.versions.toml`: AGP,
`compileSdk`/`minSdk`/`targetSdk`, `versionCode`/`versionName`, the shared setup
framework (`termux-setup-framework` `0.3.3`), the read-only terminal view
(`android-accessible-terminal` `0.3.4`), and the four `androidx.test` artifacts
(`runner`, `rules`, `ext:junit`, `uiautomator`) plus the JVM-only JUnit
dependency. The framework pins and brings the `io.github.mbanucu` Termux
integration modules (`termux-run-command` and `termux-result`, both `0.1.0`)
transitively. The app APK's direct runtime modules are the framework and the
terminal view, resolved from Maven Central; the JUnit and four test artifacts
are test-only.

Dependency verification metadata is **not** committed. Generating it on Termux
records the aarch64 `aapt2` and AGP build-tool artifacts, but F-Droid's x86_64
buildserver resolves different platform classifiers; a global
`verification-metadata.xml` would make an otherwise-valid F-Droid build fail
with a checksum error. Locking every AGP configuration has the same
platform/configuration risk. The chosen boundary is exact catalog versions with
one place to review, plus the locked Gradle distribution; a
`--write-verification-metadata` run can still be used locally when auditing a
specific dependency update:

```bash
cd android
./gradlew --write-verification-metadata sha256 assembleDebugAndroidTest
```

## Configuration cache and deprecations

`org.gradle.configuration-cache=true` is enabled in `android/gradle.properties`.

Measured on this phone for the 8.7.3 / 8.9 line (Termux aarch64, Android 15,
JDK 21):

| run | command | result |
| --- | --- | --- |
| cold, no cache entry, fresh daemon | `tools/termux-build.sh --offline assembleDebug assembleDebugAndroidTest` | `BUILD SUCCESSFUL in 22s`, 58 tasks up-to-date, cache entry stored, 23s wall |
| warm, cache reused | same command | `BUILD SUCCESSFUL in 1s`, 58 tasks up-to-date, cache entry reused, 1.8s wall |

The first full compile on this host (no `build/` output either) took 44s.

`--warning-mode all` reports no project-owned Gradle 10 or Gradle 11
deprecations on the 9.5.2 / 9.9.2 line. On the 8.7.3 / 8.9 line the only
warning was AGP's own `android.aapt2FromMavenOverride is experimental`, which is
the documented Termux workaround and is owned by the user-level
`~/.gradle/gradle.properties` (or by the script's `-P` flag), not by this
project. AGP 9.5 also announces `android.builtInKotlin=false` as deprecated
(it goes away in AGP 10); both notices share AGP's
`UNSUPPORTED_PROJECT_OPTION_USE` category, and
`android.sync.suppressAgpWarnings` in `android/gradle.properties` keeps them out
of the build log. Nothing else is suppressed.

## What is still missing

- ~~A self-hosted Termux runner in CI.~~ Added: the `Termux smoke build` job in
  `.github/workflows/android.yml` runs `tools/termux-build.sh` on
  `xplore2-termux-freebuff` (labels `self-hosted,Linux,ARM64,termux,android-arm64`).
  It is gated by the repository variable `TERMUX_RUNNER_ENABLED=true`; while that
  is unset the job is skipped. GitHub runners are per-repository for a user
  account, which is why this is a second registration on the same phone rather
  than a shared runner. The job fails closed: a broken SDK makes the documented
  script exit non-zero.
- ~~A real `fdroid build` on the 9.5.2 / 9.9.2 pair.~~ Verified locally on
  2026-11-29 with fdroidserver 2.4.6: the recipe's `prebuild` installed
  `platforms;android-35` and `build-tools;36.0.0` into an empty SDK, Gradle
  9.9.2 and AGP 9.5.2 built `assembleRelease`, and three runs produced the same
  APK sha256 (`717927589eda50ec4faacf632a3c95bc51ab6ff34e25b5455cf6a18b28c5c205`).
  See [fdroid-verification.md](fdroid-verification.md). Only F-Droid's
  buildserver can confirm its own image, the signing and the listing review; a
  stock fdroidserver 2.4.6 `gradlew-fdroid` does not know Gradle 9.9.2, so the
  image must carry the newer standalone wrapper.
