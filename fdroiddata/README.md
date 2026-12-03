# Submitting to F-Droid

`io.github.mbanucu.freebuffnative.yml` is the metadata file for
[fdroiddata](https://gitlab.com/fdroid/fdroiddata), F-Droid's app repository.
The 0.3.3 metadata is prepared in this repository. The 0.3.2 release is
published: `android-v0.3.2` points at
`2adf370c1acfeb02906a4490e939281f80a3f169`, while the recipe still names the
release-preparation squash `f8da54f4e852a32ca37cd14f0ba936e9873a5908`. The
0.2.0 submission,
[!60082](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60082), was closed
by the maintainer under the three-month maintenance policy, so it is not being
resubmitted.

## How to submit

F-Droid's data lives on GitLab (the GitHub repository is a mirror), and nothing
here has a GitLab token.

One command, if you have a personal access token with the `api` scope
(GitLab → Settings → Access Tokens):

```bash
GL_TOKEN=glpat-… python3 fdroiddata/submit.py            # fork, branch, file, MR
GL_TOKEN=glpat-… python3 fdroiddata/submit.py --rfp      # and a packaging request
python3 fdroiddata/submit.py --dry-run                   # show the calls first
```

The script prints the merge request URL. Re-running reuses the fork and reports
an existing branch, file or MR instead of overwriting.

By hand, if you prefer:

1. Register on GitLab and fork `https://gitlab.com/fdroid/fdroiddata`.
2. In the fork, add this file as `metadata/io.github.mbanucu.freebuffnative.yml`.
3. Open a merge request against `fdroid/fdroiddata` with the text below.

First-time contributors are also asked to open a request at
<https://gitlab.com/fdroid/rfp/-/issues>; the script's `--rfp` does that.

## Merge request text

```markdown
New app: freebuff-termux-setup (io.github.mbanucu.freebuffnative)

Setup companion for the freebuff-native Termux package. The app detects Termux,
shows the download budget, asks for consent, and hands one command to Termux
through RUN_COMMAND; it then reports the installer's own `--check` output.

- Source: https://github.com/MBanucu/freebuff-native-termux (GPL-3.0-or-later), subdir `android`
- Build: `gradle`, wrapper 9.9.2, AGP 9.5.2, build-tools 36.0.0, compileSdk 35,
  minSdk 24
- The APK's direct dependencies are
  `io.github.mbanucu:termux-setup-framework:0.3.3` (GPL-3.0-or-later), which
  brings the Termux integration modules
  `io.github.mbanucu:termux-run-command:0.1.0` and
  `io.github.mbanucu:termux-result:0.1.0` (MIT) transitively, and
  `io.github.mbanucu:android-accessible-terminal:0.3.4` (GPL-3.0-or-later),
  all from Maven Central; AndroidX/UI Automator are androidTest only
- INTERNET is loopback-only: it carries a running command's output back to the
  page over the framework's live-output socket; no remote host is contacted,
  nothing leaves the device, and Termux performs the download the app describes
- The app has a `fastlane/` directory inside `android/` with title, descriptions,
  changelog and screenshots taken on a device by the instrumentation test

The README documents why this is an app and not a one-line script: detection,
consent with real sizes, a status report from the installer, and recovery when
Termux's `allow-external-apps` setting blocks commands.

Update checks are manual (`UpdateCheckMode: None`) because the repository also
publishes a Termux package with its own `v*` tags; the maintainer notes explain
this.
```

## State

The 0.3.3 recipe is prepared here. Its `Builds` entry names the full hash of
the release-preparation commit; after the pull request is squashed, a follow-up
repoints it at the squashed `main` commit.

The 0.3.2 release is published. `android-v0.3.2` points at
`2adf370c1acfeb02906a4490e939281f80a3f169`; the recipe's `Builds` entry still
names the release-preparation squash
`f8da54f4e852a32ca37cd14f0ba936e9873a5908`, which carries the 0.3.2 app tree.
The tag commit only repoints that build entry, so it does not change the app.

The 0.3.1 release is published. `android-v0.3.1` points at
`eb6ab522968cfb710ed92db9d897703daea486e7`; the recipe's `Builds` entry still
names the release-preparation squash
`9035a7a052d3bbc040bf30a9d0a7b446db3e94a8`, which carries the 0.3.1 app tree.
The tag commit only repoints that build entry, so it does not change the app.

The 0.2.0 recipe was submitted as
[!60082](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60082) on
`add-io-github-mbanucu-freebuffnative`, head `eb3607f8`, and its pipeline
[`3140809667`](https://gitlab.com/fdroid/fdroiddata/-/pipelines/3140809667) was
green. The maintainer closed it under the three-month maintenance policy, so it
is not being resubmitted. The 0.2.0 `Builds` entry points at `android-v0.2.0`,
which dereferences to `35666ef91f2dac2f65ab259ca0fabb4fd87dbf44`; the tag's
`android` and `test` runs are green.

The first merge request,
[!58019](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/58019), passed its
pipeline (`git redirect`, `checkupdates`, `fdroid lint`, `fdroid rewritemeta`,
`tools check scripts`, `schema validation`, `check source code`, `fdroid build`,
`check apk`) but was closed on 2026-11-19 without merging. It is the closed
predecessor, not the current submission.

The app's toolchain was checked against a local `fdroid build` before the Maven
Central dependencies were added: AGP 9.5.2, Gradle 9.9.2 and Build Tools 36.0.0
built reproducibly from a clean SDK. That measurement predates the `0.1.0`
Termux integration modules, so it does not cover the APK bytes of the current
0.3.3 tree; the 0.2.0 submission pipeline built that earlier tree. See
[../docs/fdroid-verification.md](../docs/fdroid-verification.md).

## What fdroiddata's CI insists on

The metadata jobs are stricter than `fdroid lint`, and each failure is a rule:

- `AutoUpdateMode` must be present, even when it is `None`.
- The summary is not allowed in the YAML: it belongs in
  `metadata/<appid>/en-US/summary.txt`. `make-summary-translatable.py` performs
  that migration and fails on purpose so you commit the result.
- Gradle output discovery looks under `<subdir>/build/outputs/apk`, which an AGP
  multi-module project never writes to; `output:` has to name `app/build/...`.

## After the merge request is open

The metadata jobs (`test YAML 1.2`, `test strip EXIF`, `test weblate merge
conflict`) run on the fork. A pipeline started through the API is not attached to
the merge request, so start one from the request itself:

```bash
glab api -X POST /projects/fdroid%2Ffdroiddata/merge_requests/<iid>/pipelines
```

`submit.py` does that for you.

## After it is merged

- `fdroid build io.github.mbanucu.freebuffnative:6` reproduces the build locally.
- Bump `Builds`, `CurrentVersion` and `CurrentVersionCode` in the YAML together
  with the next `android-v*` tag, and replace `Builds.commit` with that tag's
  commit hash; that is the whole update.

## Before clicking submit

- `versionName`/`versionCode` in `android/gradle/libs.versions.toml` must match
  the `Builds` entry, and the fastlane changelog file must exist for that
  versionCode.
- The tag must exist on GitHub and point at a commit that builds. The 0.2.0
  release used `android-v0.2.0`; `android-v0.3.2` is the published tag for the
  0.3.2 entry and points at `2adf370c1acfeb02906a4490e939281f80a3f169`, and
  `android-v0.3.3` is created for the prepared 0.3.3 entry. Check
  `git ls-remote --tags` before submitting.
- `Builds.commit` must be a full 40-character commit hash, not the tag name:
  fdroiddata records the tree it reviewed, and a tag can move afterwards. For
  0.3.2 it is the release-preparation squash
  `f8da54f4e852a32ca37cd14f0ba936e9873a5908`; the tag commit
  `2adf370…` only repoints that entry and leaves the app tree unchanged.
  `bash test/android-test.sh` rejects a tag there.
- `bash test/fdroid-metadata-test.sh` verifies the recipe's id, version, name,
  YAML shape and commit; `bash test/android-test.sh` verifies the rest of the
  Android scaffold. On a pull request a `Builds.commit` that is not yet
  reachable from `origin/main` is a warning; on `main` and tags it is a failure.
  The `F-Droid metadata` job runs both scripts on every pull request.
