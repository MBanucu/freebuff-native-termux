#!/usr/bin/env python3
"""Check the hand-maintained F-Droid recipe against the app that it builds.

Prints one tab-separated line per check: "ok<TAB>message" or
"fail<TAB>message<TAB>detail".  A "warn<TAB>message" line is a check that is
expected to fail before the pull request merges, such as a Builds.commit that
is not on main yet; warnings do not change the exit status.

Nothing here needs an Android SDK, a device, or the network.  The recipe is
parsed with PyYAML when it is installed, otherwise with Ruby's Psych or yq.

    python3 test/fdroid-metadata-check.py
    python3 test/fdroid-metadata-check.py --allow-unmerged-commit
"""

import argparse
import json
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ANDROID = ROOT / "android"
APP = ANDROID / "app" / "src" / "main"
GRADLE = ANDROID / "app" / "build.gradle.kts"
CATALOG = ANDROID / "gradle" / "libs.versions.toml"
STRINGS = APP / "res" / "values" / "strings.xml"
FASTLANE = ANDROID / "fastlane" / "metadata" / "android" / "en-US"
FDROIDDATA = ROOT / "fdroiddata"

EXPECTED_PREBUILD = ["sdkmanager 'platforms;android-35' 'build-tools;36.0.0'"]
EXPECTED_OUTPUT = "app/build/outputs/apk/release/*.apk"

failed = 0


def check(condition, message, detail=""):
    global failed
    if condition:
        print("ok\t" + message)
    else:
        failed += 1
        print("fail\t" + message + "\t" + str(detail))


def warn(message):
    print("warn\t" + message)


def read(path):
    try:
        return path.read_text(encoding="utf-8")
    except OSError:
        return ""


def catalog_version(text, name):
    match = re.search(
        r"^" + re.escape(name) + r'\s*=\s*"([^"]+)"', text, re.MULTILINE)
    return match.group(1) if match else None


def is_truthy_yes(value):
    return value is True or (
        isinstance(value, str) and value.strip().lower() in ("yes", "true"))


def load_recipe(path):
    """Parse the recipe, using the first YAML parser that is available.

    PyYAML keeps the check dependency-free on a machine that has it.  Ruby is
    part of the hosted ubuntu image, so the CI job still parses YAML when the
    runner's Python has no PyYAML.  yq is the last fallback.
    """

    text = read(path)
    if not text.strip():
        check(False, "the recipe is not empty", path)
        return None

    try:
        import yaml  # type: ignore
    except ImportError:
        yaml = None

    if yaml is not None:
        try:
            data = yaml.safe_load(text)
        except yaml.YAMLError as error:
            check(False, "the recipe parses as YAML", error)
            return None
        if not isinstance(data, dict):
            check(False, "the recipe is a YAML mapping", type(data).__name__)
            return None
        check(True, "the recipe parses as YAML (PyYAML)")
        return data

    ruby = shutil.which("ruby")
    if ruby is not None:
        result = subprocess.run(
            [ruby, "-ryaml", "-rjson", "-e",
             "print JSON.generate(YAML.safe_load(STDIN.read))"],
            input=text, text=True, capture_output=True, check=False)
        if result.returncode != 0:
            check(False, "the recipe parses as YAML", result.stderr.strip())
            return None
        try:
            data = json.loads(result.stdout)
        except json.JSONDecodeError as error:
            check(False, "the recipe parses as YAML", error)
            return None
        if not isinstance(data, dict):
            check(False, "the recipe is a YAML mapping", type(data).__name__)
            return None
        check(True, "the recipe parses as YAML (Ruby Psych)")
        return data

    yq = shutil.which("yq")
    if yq is not None:
        result = subprocess.run(
            [yq, "-o=json", "."],
            input=text, text=True, capture_output=True, check=False)
        if result.returncode != 0:
            check(False, "the recipe parses as YAML", result.stderr.strip())
            return None
        try:
            data = json.loads(result.stdout)
        except json.JSONDecodeError as error:
            check(False, "the recipe parses as YAML", error)
            return None
        if not isinstance(data, dict):
            check(False, "the recipe is a YAML mapping", type(data).__name__)
            return None
        check(True, "the recipe parses as YAML (yq)")
        return data

    check(False, "a YAML parser is available",
          "install PyYAML, Ruby, or yq; no network is used")
    return None


def git(*args):
    return subprocess.run(
        ["git", "-C", str(ROOT), *args],
        text=True, capture_output=True, check=False)


def main():
    parser = argparse.ArgumentParser(
        description="Check the F-Droid recipe against the Android app.")
    parser.add_argument(
        "--allow-unmerged-commit", action="store_true",
        help="warn instead of failing when Builds.commit is not reachable "
             "from origin/main yet (pull requests)")
    args = parser.parse_args()

    for path in (GRADLE, CATALOG, STRINGS, FASTLANE / "title.txt"):
        check(path.is_file(), "the file exists: " + str(path.relative_to(ROOT)),
              path)

    gradle = read(GRADLE)
    catalog = read(CATALOG)

    application_id_match = re.search(
        r'applicationId\s*=\s*"([^"]+)"', gradle)
    namespace_match = re.search(r'namespace\s*=\s*"([^"]+)"', gradle)
    application_id = application_id_match.group(1) if application_id_match else None
    namespace = namespace_match.group(1) if namespace_match else None

    check(application_id is not None,
          "app/build.gradle.kts sets applicationId", gradle)
    check(namespace is not None,
          "app/build.gradle.kts sets namespace", gradle)
    check(application_id is not None and namespace == application_id,
          "namespace matches applicationId",
          None if not application_id else namespace)

    recipes = sorted(FDROIDDATA.glob("*.yml"))
    check(len(recipes) == 1,
          "fdroiddata has exactly one recipe",
          ", ".join(path.name for path in recipes) or "none")
    if not recipes:
        sys.exit(1)
    recipe = recipes[0]
    check(application_id is not None and recipe.stem == application_id,
          "the recipe filename matches applicationId",
          recipe.stem + " != " + str(application_id))

    data = load_recipe(recipe)
    if data is not None:
        check("Builds" in data, "the recipe has a Builds entry", data.keys())
        check("AutoUpdateMode" in data, "the recipe sets AutoUpdateMode")
        check("UpdateCheckMode" in data, "the recipe sets UpdateCheckMode")

    version_name = catalog_version(catalog, "appVersionName")
    version_code = catalog_version(catalog, "appVersionCode")
    check(catalog.strip() != "", "the version catalog exists")
    check(version_name is not None, "the catalog sets appVersionName", version_name)
    check(version_code is not None, "the catalog sets appVersionCode", version_code)
    check(re.search(r"versionName\s*=\s*"
                    r"libs\.versions\.appVersionName\.get\(\)", gradle)
          is not None,
          "the app reads versionName from the catalog")
    check(re.search(r"versionCode\s*=\s*"
                    r"libs\.versions\.appVersionCode\.get\(\)\.toInt\(\)", gradle)
          is not None,
          "the app reads versionCode from the catalog")

    build = None
    if data is not None:
        builds = data.get("Builds")
        check(isinstance(builds, list) and bool(builds),
              "Builds is a non-empty list", builds)
        if isinstance(builds, list):
            for entry in builds:
                if (isinstance(entry, dict)
                        and version_code is not None
                        and str(entry.get("versionCode", "")).strip() == version_code):
                    build = entry
                    break
            check(build is not None,
                  "Builds has an entry for versionCode " + str(version_code),
                  builds)

    if build is not None:
        build_name = str(build.get("versionName", "")).strip()
        build_code = str(build.get("versionCode", "")).strip()
        check(version_name is not None and build_name == version_name,
              "Builds.versionName matches the catalog", build_name)
        check(version_code is not None and build_code == version_code,
              "Builds.versionCode matches the catalog", build_code)
        check(str(data.get("CurrentVersion", "")).strip() == version_name,
              "CurrentVersion matches the catalog",
              data.get("CurrentVersion"))
        check(str(data.get("CurrentVersionCode", "")).strip() == version_code,
              "CurrentVersionCode matches the catalog",
              data.get("CurrentVersionCode"))

    if version_code is not None:
        changelog = FASTLANE / "changelogs" / (version_code + ".txt")
        check(changelog.is_file() and changelog.stat().st_size > 0,
              "the fastlane changelog exists for versionCode " + version_code,
              str(changelog.relative_to(ROOT)))

    strings = {}
    try:
        strings_root = ET.parse(STRINGS).getroot()
        strings = {item.get("name"): (item.text or "")
                   for item in strings_root.findall("string")}
        check(True, "strings.xml parses")
    except (OSError, ET.ParseError) as error:
        check(False, "strings.xml parses", error)

    app_name = strings.get("app_name", "").strip()
    title = read(FASTLANE / "title.txt").strip()
    auto_name = None if data is None else str(data.get("AutoName", "")).strip()

    check(bool(app_name), "strings.xml defines app_name", app_name)
    if auto_name is not None:
        check(auto_name == app_name, "AutoName matches app_name",
              auto_name + " != " + app_name)
        check(auto_name == title, "AutoName matches the fastlane title",
              auto_name + " != " + title)
    check(title == app_name, "the fastlane title matches app_name",
          title + " != " + app_name)

    if data is not None:
        commit = ""
        if build is not None:
            subdir = str(build.get("subdir", "")).strip()
            check(subdir == "android", "Builds.subdir is android", subdir)

            gradle_value = build.get("gradle")
            check(isinstance(gradle_value, list) and len(gradle_value) == 1
                  and is_truthy_yes(gradle_value[0]),
                  "Builds.gradle builds with the wrapper", gradle_value)

            prebuild = build.get("prebuild")
            # fdroiddata's rewritemeta writes a one-item prebuild as a scalar.
            if isinstance(prebuild, str):
                prebuild = [prebuild]
            check(prebuild == EXPECTED_PREBUILD,
                  "Builds.prebuild installs the pinned SDK packages", prebuild)

            output = str(build.get("output", "")).strip()
            check(output == EXPECTED_OUTPUT,
                  "Builds.output names the release APK", output)

            commit = str(build.get("commit", "")).strip()

        full_hash = re.fullmatch(r"[0-9a-f]{40}", commit) is not None
        check(full_hash, "Builds.commit is a full 40-character hash",
              commit or "missing")

        if not full_hash:
            pass
        elif git("rev-parse", "--git-dir").returncode != 0:
            message = "not a git checkout; cannot check Builds.commit " + commit[:8]
            if args.allow_unmerged_commit:
                warn(message)
            else:
                check(False, "Builds.commit is reachable from origin/main", message)
        else:
            base = None
            for ref in ("refs/remotes/origin/main", "refs/heads/main"):
                if git("rev-parse", "--verify", "--quiet", ref).returncode == 0:
                    base = ref
                    break

            exists = git("cat-file", "-e", commit + "^{commit}").returncode == 0
            if not exists:
                message = ("Builds.commit " + commit[:8] +
                           " is not in this checkout; an unmerged commit is "
                           "expected on a pull request")
                if args.allow_unmerged_commit:
                    warn(message)
                else:
                    check(False, "Builds.commit exists in the checkout",
                          "git cat-file -e " + commit + "^{commit}")
            elif base is None:
                message = "cannot find origin/main to check Builds.commit"
                if args.allow_unmerged_commit:
                    warn(message)
                else:
                    check(False, "Builds.commit is reachable from origin/main",
                          message)
            else:
                reachable = git(
                    "merge-base", "--is-ancestor", commit, base).returncode == 0
                label = base.replace("refs/remotes/", "").replace("refs/heads/", "")
                if reachable:
                    check(True, "Builds.commit is reachable from " + label)
                elif args.allow_unmerged_commit:
                    warn("Builds.commit " + commit[:8] +
                         " is not reachable from " + label + " yet; that is "
                         "expected before the pull request merges")
                else:
                    check(False, "Builds.commit is reachable from " + label,
                          commit + " is not an ancestor of " + label)

    if failed:
        sys.exit(1)
    sys.exit(0)


if __name__ == "__main__":
    main()
