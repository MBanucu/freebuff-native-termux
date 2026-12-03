# Where to publish

F-Droid only indexes APKs built from source; Termux packages live in APT
repositories. That constraint decides the order of the channels below, and it is
why "get it on F-Droid" cannot mean "get the .deb on F-Droid".

| channel | what a user types | state |
| --- | --- | --- |
| Signed APT repository (GitHub Pages) | `pkg install freebuff-repo && pkg install freebuff-native` | live, both architectures, updates through `pkg` |
| Release debs | `pkg install ./freebuff-native_<version>_<arch>.deb` | live on `v1.2.1` |
| TUR | `pkg install freebuff-native` after `tur-repo` | recipe draft in `tur/`, request open at termux-user-repository/tur#3109 |
| F-Droid | install an app, then set up Termux | the 0.3.3 app is tagged [`android-v0.3.3`](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.3) and published; signed APK SHA-256 `620ee0ec53e9215b37c65f1d8db2fa165f9725081fe02b89ec3a20d31005f79f`; the [android](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47188916065) and [test](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47188915670) tag runs are green; the 0.2.0 submission [!60082](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60082) had a green pipeline but was closed by the maintainer under the three-month maintenance policy and is not being resubmitted; a local `fdroid build` of the 9.5.2 line passes ([verification](fdroid-verification.md)) |
| Upstream docs | a Termux line in freebuff's docs | comment on CodebuffAI/freebuff#1688; no PR yet |

## APT repository

`packaging/termux/repo/` builds the tree, `freebuff-repo` adds the source and the
key, and `.github/workflows/apt-repo.yml` publishes it on tags. The `github-pages`
environment accepts the `main` branch and `v*` tags; a tag deploy is rejected
otherwise, which is what happened on the first `v1.1.0` run.

The tag is the version. `packaging/termux/repo/release-version.sh` strips the
leading `v`, so `v1.2.0` publishes `freebuff-native_1.2.0_<arch>.deb` and
`freebuff-repo_1.2.0_all.deb`. One tag sets both `FREEBUFF_PKG_VERSION` and
`FREEBUFF_REPO_VERSION`; the defaults in `build-deb.sh` and
`build-repo-package.sh` exist only for a local build. A manual
`workflow_dispatch` has no tag, so it requires a bare `X.Y.Z` `version` input and
runs the same validation instead of falling back to `main`.

`packaging/termux/repo/check-version.py` runs after the build and before signing
or uploading. In CI it downloads `dists/stable/main/binary-<arch>/Packages`
from the live repository and compares each built `.deb` with the SHA256 of the
same package and version. An unpublished version passes (a first publish has no
index; a 404 is not an error), and an identical rebuild passes because a re-run
is harmless. The same version with different contents fails: apt does not
reinstall a version it already has, so a rebuilt file under a published number
would reach no one. Fixing a published package therefore means a new tag, never
a rebuilt `.deb`.

The guard also works offline. With `--index-dir public` it reads a repository
tree built in the workspace. With no index and no network it can only check that
the freshly built `.deb` files exist, so it cannot detect a conflict with the
deployed repository; CI always passes `--index-url` and the two required
architectures. `test/apt-version-test.sh` covers the tag/dispatch derivation and
the unpublished, identical and changed-content outcomes on every pull request,
without network or a device.

The signing key lives only in the `APT_GPG_PRIVATE_KEY` secret. Losing it means a
new key and a new `freebuff-repo` release, so it should be backed up somewhere
the maintainer controls.

`packaging/termux/repo/check-signing-key.sh` runs in the publish job right after
the secret is imported and before anything is uploaded. It compares the primary
fingerprint of the imported secret with the key in
`packaging/termux/repo/freebuff.gpg`, and the full fingerprint set, so armor and
comment differences in the file do not matter but a missing subkey does. A
mismatch fails the job with both fingerprints named and stops the deploy: the
secret would sign while `freebuff-repo` installs the committed key, so every
client's `apt update` would fail with `NO_PUBKEY` even though the deploy reported
success.

When that check fails, either restore the secret that matches the committed key,
or, if the rotation is intended, re-export the new public key over
`packaging/termux/repo/freebuff.gpg`:

    gpg --export --armor <new fingerprint> > packaging/termux/repo/freebuff.gpg

and release a new `freebuff-repo` version, because installed clients keep the old
key until the package replaces it. `test/signing-key-test.sh` covers the
matching and rotated cases with throwaway keys on every pull request, without
reading the real secret.

## TUR

The draft is a normal TUR recipe: it builds the tagged archive, compiles the
shim for the target architecture, and installs the modules next to the entry
point. Two questions decide whether it can be merged:

1. TUR policy declines packages that are "few lines of scripting code". The
   payload is ~1.3k lines of bash plus a C shim and a test suite, and the
   request says so explicitly.
2. The 136 MB binary is fetched at runtime. If TUR requires it in the package,
   the recipe needs a subpackage and a mirror, which changes the release process.

`arm` and `i686` are excluded: the installer resolves the glibc loader by name
and has no path for them.

## F-Droid

`android/` builds `freebuff-termux-setup`, a setup companion, not a freebuff
distribution. It runs the shared `termux-setup-framework` navigation shell and
preflight, shows the download budget and sources on the consent page, sends one
command through `RUN_COMMAND`, and reports `--check` on the shared result
screen as one merged Result card. A status-only check has no raw terminal or
copy action; install and uninstall results keep the read-only terminal and copy.
The menu footer and About page show the packaged app version, the framework
version, and the agent and its capabilities.

The 0.3.3 app is tagged
[`android-v0.3.3`](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.3)
and published. The 0.2.0 submission was closed and is not being resubmitted:

- `android-v0.2.0` points at `35666ef91f2dac2f65ab259ca0fabb4fd87dbf44`; the
  tag's `android` and `test` runs are green.
- `android-v0.3.0` points at `db4f599882a3371aa178f493800e36e0a1edc666`, is
  [published](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.0),
  and its signed APK SHA-256 is
  `17581f0c12eeb260459565dfbce03ccd2353e4bfd81ec8722cf24ddfea55ebbe`; the
  `android` and `test` gates are green:
  [46955492602](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46955492602)
  and [46955492718](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46955492718).
- `android-v0.3.1` points at `eb6ab522968cfb710ed92db9d897703daea486e7`, is
  [published](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.1),
  and its signed APK SHA-256 is
  `5743d5ba99e9b1ec91ec6e2c302f2e3bf50199c724eacab153c46d28f9e2b439`; the
  `android` and `test` gates are green:
  [46998762211](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46998762211)
  and [46998761827](https://github.com/MBanucu/freebuff-native-termux/actions/runs/46998761827).
- `android-v0.3.3` points at `3ff448206bcbc32516008a3268f7f3693823ab41`, is
  [published](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.3),
  and its signed APK SHA-256 is
  `620ee0ec53e9215b37c65f1d8db2fa165f9725081fe02b89ec3a20d31005f79f`; the
  `android` and `test` gates are green:
  [47188916065](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47188916065)
  and [47188915670](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47188915670).
- `android-v0.3.2` points at `2adf370c1acfeb02906a4490e939281f80a3f169`, is
  [published](https://github.com/MBanucu/freebuff-native-termux/releases/tag/android-v0.3.2),
  and its signed APK SHA-256 is
  `f924a5ff04bdc825ea2dac22757ccc51a3116f93ab295bcf8e4eb65cc1003156`; the
  `android` and `test` gates are green:
  [47077853277](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47077853277)
  and [47077853177](https://github.com/MBanucu/freebuff-native-termux/actions/runs/47077853177).
- Merge request
  [!60082](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60082) was
  opened on `add-io-github-mbanucu-freebuffnative`, head `eb3607f8`, with
  pipeline [`3140809667`](https://gitlab.com/fdroid/fdroiddata/-/pipelines/3140809667)
  green, then closed by the maintainer under the three-month maintenance policy.
  It is not being resubmitted.
- The closed predecessor,
  [!58019](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/58019), passed
  its pipeline but was closed on 2026-11-19 without merging; it is not the
  current submission.
- Build and device checks are green: CI compiles the app, and
  `test/android-e2e.py` runs the instrumentation tests against a real Termux,
  including the shared Overview/Setup pages, consent page and real check result
  on the merged Result card. The framework's own instrumentation covers the
  result terminal and copy path. The e2e run records the flow with screenstream
  and can still write the fastlane stills (`--screenshots`).
- A local `fdroid build` of the 9.5.2 / 9.9.2 line passes
  ([fdroid-verification.md](fdroid-verification.md)); that measurement predates
  the 0.3.3 dependency set, so it is toolchain evidence, not a hash for this
  tree.
- Expect the reviewer to ask why this is an app rather than a script — the
  answer is consent, detection, status, and recovery when Termux blocks
  commands, plus the precedent of Nix-on-Droid downloading its runtime outside
  F-Droid.

The app's `INTERNET` permission is used only for the framework's loopback
live-output socket, which carries a running command's output back to the page.
No remote host is contacted and nothing leaves the device; the installer in
Termux performs the download, visibly. The APK's runtime dependencies are
the shared `termux-setup-framework` and the Termux modules it brings
(`termux-run-command`, `termux-result`), plus `android-accessible-terminal`;
only AndroidX and UI Automator are `androidTest`-only.

## What actually drives adoption

A link from the upstream project reaches far more users than any repository
listing, because people start at freebuff's own install page. The package
listing is the thing that link can point at.
