#!/usr/bin/env python3
"""Fail if android-emulator-runner's `script:` stops being a single line.

reactivecircus/android-emulator-runner splits its `script` input on newlines
and runs every line as its own `/bin/sh -c`. Shell state therefore does not
survive a newline, which is why the `emulator-e2e` job keeps the whole block
in `ci/emulator-e2e.sh` and calls it as one command. An inlined multi-line
block is split into separate shells and fails with a syntax error from the
line that started the construct (the `if` here is closed by an `else` in a
different process).

    python3 test/emulator-script-test.py [workflow.yml]

Checks, with no device and no emulator:

  * the workflow has a step using reactivecircus/android-emulator-runner;
  * its `script` value is a single non-empty line;
  * that line calls a file under `ci/` which exists and is executable.

The optional argument points at another copy of the workflow. It is used to
prove the guard fails on a mutated file; the script it names is still resolved
against this repository, because that is where the file is committed.

PyYAML is used when importable; without it the guard uses an exact
indentation-based read of the `script:` key. Without it the guard falls back to an exact
indentation-based read of the one `script:` key under the action's `with:`
block, which accepts only the plain one-line form.
"""

from __future__ import annotations

import os
import re
import shlex
import sys
from pathlib import Path

ACTION = "reactivecircus/android-emulator-runner"
HINT = (
    f"{ACTION} splits `script` on newlines and runs every line as its own "
    "/bin/sh -c, so shell state does not survive a newline. Keep the block in "
    "a file under ci/ and call that file as one command."
)

root = Path(__file__).resolve().parent.parent
workflow = (
    Path(sys.argv[1])
    if len(sys.argv) > 1
    else root / ".github/workflows/emulator-e2e.yml"
)

failures: list[str] = []


def fail(message: str) -> None:
    failures.append(message)
    print(f"  FAIL  {message}")


def ok(message: str) -> None:
    print(f"  ok    {message}")


def check_command(value: str) -> None:
    """Require the one-line command to call an executable script file."""
    try:
        tokens = shlex.split(value, comments=True)
    except ValueError as exc:
        fail(f"cannot read the script command {value!r}: {exc}")
        return

    refs = []
    for token in tokens:
        candidate = token[2:] if token.startswith("./") else token
        if candidate.startswith("ci/"):
            refs.append(candidate)

    if not refs:
        fail(
            "the script command does not call a file under ci/: "
            f"{value!r}"
        )
        return

    scripts_dir = (root / "ci").resolve()
    for ref in refs:
        path = (root / ref).resolve()
        if scripts_dir not in path.parents:
            fail(f"{ref} is outside ci/")
        elif not path.is_file():
            fail(f"{ref} does not exist")
        elif not os.access(path, os.X_OK):
            fail(f"{ref} is not executable")
        else:
            ok(f"{ref} exists and is executable")


def entries_from_yaml(text: str):
    """Return (value, style, single_line) per emulator step, or None.

    None means PyYAML is not installed, so the caller uses the text fallback.
    """
    try:
        import yaml
    except ImportError:
        return None

    try:
        document = yaml.compose(text)
    except yaml.YAMLError as exc:
        fail(f"{workflow} is not valid YAML: {exc}")
        return []

    if not isinstance(document, yaml.MappingNode):
        fail(f"{workflow} is not a YAML mapping")
        return []

    def mapping(node, key):
        if not isinstance(node, yaml.MappingNode):
            return None
        for key_node, value_node in node.value:
            if isinstance(key_node, yaml.ScalarNode) and key_node.value == key:
                return value_node
        return None

    def scalar(node):
        return node.value if isinstance(node, yaml.ScalarNode) else None

    jobs = mapping(document, "jobs")
    entries = []
    job_list = jobs.value if isinstance(jobs, yaml.MappingNode) else []
    for _job_name, job_node in job_list:
        steps = mapping(job_node, "steps")
        if not isinstance(steps, yaml.SequenceNode):
            continue
        for step in steps.value:
            uses = scalar(mapping(step, "uses")) or ""
            if not uses.startswith(ACTION):
                continue
            script = mapping(mapping(step, "with"), "script")
            if script is None:
                fail(f"the step using {ACTION} has no script input")
                continue
            if not isinstance(script, yaml.ScalarNode):
                fail("the script input is not a scalar")
                continue
            entries.append(
                (
                    script.value,
                    script.style,
                    script.start_mark.line == script.end_mark.line,
                )
            )
    return entries


def fallback_line_rest(raw: str) -> str:
    """Drop an inline comment from a plain scalar on one source line."""
    value = raw.strip()
    if value.startswith("#"):
        return ""
    return re.split(r"\s+#", value, maxsplit=1)[0].rstrip()


def entries_from_text(text: str):
    """Exact indentation read of the action's `with: script:` line."""
    lines = text.splitlines()
    entries = []
    for index, line in enumerate(lines):
        if not re.match(rf"^\s*uses:\s*{re.escape(ACTION)}(?:@|\s|$)", line):
            continue

        uses_indent = len(line) - len(line.lstrip())
        end = len(lines)
        for following in range(index + 1, len(lines)):
            candidate = lines[following]
            if not candidate.strip():
                continue
            indent = len(candidate) - len(candidate.lstrip())
            if indent < uses_indent or (
                indent <= uses_indent and candidate.lstrip().startswith("- ")
            ):
                end = following
                break

        found = []
        for following in range(index + 1, end):
            match = re.match(r"^(\s*)script:(.*)$", lines[following])
            if match:
                found.append((following, len(match.group(1)), match.group(2)))
        if not found:
            fail(f"the step using {ACTION} has no script input")
            continue
        if len(found) > 1:
            fail("the step using the action has more than one script input")
            continue

        line_number, indent, raw = found[0]
        value = fallback_line_rest(raw)
        single_line = True
        for following in range(line_number + 1, end):
            candidate = lines[following]
            if not candidate.strip():
                continue
            if len(candidate) - len(candidate.lstrip()) > indent:
                single_line = False
            break
        style = None
        stripped = raw.strip()
        if stripped.startswith(("|", ">")):
            style = stripped[0]
        elif stripped.startswith(("\"", "'")):
            style = stripped[0]
        entries.append((value, style, single_line))
    return entries


def main() -> int:
    print(f"the script input of {workflow} is one command")
    try:
        text = workflow.read_text(encoding="utf-8")
    except OSError as exc:
        fail(f"cannot read {workflow}: {exc}")
        text = ""

    entries = entries_from_yaml(text) if text else None
    if entries is None:
        entries = entries_from_text(text)

    if not entries and not failures:
        fail(f"no step in {workflow} uses {ACTION}")

    for value, style, single_line in entries:
        line_ok = True
        if style in ("|", ">"):
            fail("the script input is a multi-line YAML block instead of one line")
            line_ok = False
        elif style in ("\"", "'"):
            fail("the script input is quoted; use the plain one-line form")
            line_ok = False
        elif not single_line:
            fail("the script input spans more than one source line")
            line_ok = False
        elif not value.strip():
            fail("the script input is empty")
            line_ok = False
        elif "\n" in value or "\r" in value:
            fail("the script input contains more than one line")
            line_ok = False

        if line_ok:
            ok(f"script is one non-empty line: {value}")
            check_command(value)

    if failures:
        print()
        print(f"hint: {HINT}")
        print()
        print(f"{len(failures)} emulator script check(s) failed")
        return 1

    print()
    print("emulator script checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
