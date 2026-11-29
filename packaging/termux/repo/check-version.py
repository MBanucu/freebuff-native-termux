#!/usr/bin/env python3
"""Refuse to rebuild an already published Debian package version.

apt does not reinstall a version it already has. If a new .deb is uploaded
under a version that is already in the repository index with different
contents, existing installs keep the old file and `pkg upgrade` reports nothing
to do. This guard compares the freshly built .deb files with the published
Packages indexes and fails on that mismatch.

    packaging/termux/repo/check-version.py --version 1.2.0 --deb-dir dist \\
        --index-url https://example.test/dists/stable/main

The index can also be read from a local repository tree, which is what an
offline build does:

    packaging/termux/repo/check-version.py --version 1.2.0 --deb-dir dist \\
        --index-dir public

Without either option it looks for ./public. If that does not exist it only
checks the freshly built debs: an offline build cannot see the deployed index,
so it cannot detect a conflict with it. Pass --require-arch to CI-only
architectures that must have been built.

An unpublished version passes (a first publish has no index entry) and an
identical rebuild passes (a re-run is harmless). A version already published
with a different SHA256 fails with exit status 1.
"""

from __future__ import annotations

import argparse
import hashlib
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

# <package>_<version>_<arch>.deb. Debian versions have no underscore, so the
# separator is unambiguous and the filename is enough to identify a build.
DEB_RE = re.compile(
    r"^(?P<package>[A-Za-z0-9][A-Za-z0-9+.-]*)"
    r"_(?P<version>[^_]+)"
    r"_(?P<arch>[A-Za-z0-9][A-Za-z0-9_-]*)\.deb$"
)


class GuardError(Exception):
    """A condition that makes the comparison impossible, not a conflict."""


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_packages(text: str) -> list[dict[str, str]]:
    """Parse a Debian Packages file into stanzas.

    Continuation lines (Description and friends) are irrelevant here, so only
    the first line of each field is kept.
    """
    stanzas: list[dict[str, str]] = []
    current: dict[str, str] = {}
    for raw in text.splitlines():
        if not raw.strip():
            if current:
                stanzas.append(current)
                current = {}
            continue
        if raw[0] in " \t":
            continue
        key, separator, value = raw.partition(":")
        if separator:
            current[key.strip()] = value.strip()
    if current:
        stanzas.append(current)
    return stanzas


def find_main_dir(path: Path) -> Path:
    """Accept a repository root, dists/stable/main, or a binary-* directory."""
    if (path / "dists/stable/main").is_dir():
        return path / "dists/stable/main"
    if path.is_dir() and any(path.glob("binary-*/Packages")):
        return path
    raise GuardError(f"{path} has no dists/stable/main Packages index")


def normalize_index_url(url: str) -> str:
    url = url.rstrip("/")
    if not url.endswith("/dists/stable/main"):
        url += "/dists/stable/main"
    return url


def fetch_packages(base_url: str, arch: str) -> str | None:
    """Download one architecture's Packages file; None means no index yet."""
    url = f"{base_url}/binary-{arch}/Packages"
    try:
        with urllib.request.urlopen(url, timeout=20) as response:
            return response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            print(f"[.] {arch}: no published index yet ({url})")
            return None
        raise GuardError(f"cannot read {url}: HTTP {exc.code}") from exc
    except (urllib.error.URLError, OSError) as exc:
        reason = getattr(exc, "reason", exc)
        raise GuardError(
            f"cannot read {url}: {reason}; "
            "pass --index-dir for an offline check"
        ) from exc


def load_built(deb_dir: Path, version: str) -> list[tuple[str, str, str, Path, str]]:
    if not deb_dir.is_dir():
        raise GuardError(f"no such directory: {deb_dir}")

    built: list[tuple[str, str, str, Path, str]] = []
    for path in sorted(deb_dir.glob("*.deb")):
        match = DEB_RE.match(path.name)
        if not match:
            raise GuardError(f"cannot read package name/version/arch from {path.name}")
        if match.group("version") != version:
            continue
        built.append(
            (
                match.group("package"),
                version,
                match.group("arch"),
                path,
                sha256(path),
            )
        )
    if not built:
        raise GuardError(f"no .deb for version {version} in {deb_dir}")
    return built


def load_indexes(args: argparse.Namespace, needed_arches: list[str]) -> dict[str, list[dict[str, str]]]:
    indexes: dict[str, list[dict[str, str]]] = {}

    local_dir: Path | None = None
    if args.index_dir:
        local_dir = find_main_dir(Path(args.index_dir))
    elif not args.index_url:
        default = Path("public")
        if (default / "dists/stable/main").is_dir():
            local_dir = default / "dists/stable/main"

    if local_dir is not None:
        for packages in sorted(local_dir.glob("binary-*/Packages")):
            arch = packages.parent.name.removeprefix("binary-")
            indexes[arch] = parse_packages(packages.read_text(encoding="utf-8"))
        if not indexes:
            raise GuardError(f"no binary-*/Packages index under {local_dir}")
        return indexes

    if args.index_url:
        base = normalize_index_url(args.index_url)
        for arch in needed_arches:
            text = fetch_packages(base, arch)
            if text is not None:
                indexes[arch] = parse_packages(text)
        return indexes

    print("[.] no repository index in the workspace; only the freshly built debs can be checked")
    return indexes


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Refuse to publish a version whose contents already changed."
    )
    parser.add_argument("--version", required=True, help="version being built")
    parser.add_argument("--deb-dir", default="dist", help="directory of freshly built debs")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--index-dir", help="local repository tree (public/ or dists/stable/main)")
    source.add_argument("--index-url", help="base URL of dists/stable/main")
    parser.add_argument(
        "--require-arch",
        action="append",
        default=[],
        metavar="ARCH",
        help="fail unless freebuff-native_<version>_<ARCH>.deb was built",
    )
    args = parser.parse_args(argv)

    try:
        built = load_built(Path(args.deb_dir), args.version)

        for arch in args.require_arch:
            if not any(pkg == "freebuff-native" and a == arch for pkg, _, a, _, _ in built):
                raise GuardError(f"freebuff-native {args.version} for {arch} was not built")

        needed = sorted(
            {arch for _, _, arch, _, _ in built if arch != "all"}
            | set(args.require_arch)
        )
        indexes = load_indexes(args, needed)

        failures = 0
        for package, version, arch, path, digest in built:
            candidates = sorted(indexes) if arch == "all" else ([arch] if arch in indexes else [])
            if not candidates:
                print(f"[.] {package} {version} {arch}: no published index for this architecture")
                continue

            published: list[tuple[str, str, str]] = []
            for index_arch in candidates:
                for stanza in indexes[index_arch]:
                    if (
                        stanza.get("Package") == package
                        and stanza.get("Version") == version
                    ):
                        published.append(
                            (
                                index_arch,
                                stanza.get("SHA256", "").lower(),
                                stanza.get("Filename", ""),
                            )
                        )

            if not published:
                print(f"[+] {package} {version} {arch}: not published yet")
                continue

            seen: set[tuple[str, str]] = set()
            for index_arch, published_sum, filename in published:
                if (published_sum, filename) in seen:
                    continue
                seen.add((published_sum, filename))
                if published_sum == digest:
                    print(
                        f"[=] {package} {version} {arch}: already published, unchanged "
                        f"({filename or index_arch})"
                    )
                else:
                    failures += 1
                    print(
                        f"::error::{package} {version} {arch}: already published with different contents"
                    )
                    print(f"  published sha256 {published_sum or '(missing)'}  {filename or index_arch}")
                    print(f"  built     sha256 {digest}  {path}")

        if failures:
            print(
                "A published version cannot be replaced; apt will not reinstall it. "
                "Bump the version/tag and publish again.",
                file=sys.stderr,
            )
            return 1
        return 0
    except GuardError as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
