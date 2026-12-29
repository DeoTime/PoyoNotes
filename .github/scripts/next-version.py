#!/usr/bin/env python3
# Usage: next-version.py <last tag or ""> <its CHANGELOG.md> [<file>]. Prints the version of the next release, such as 1.2.0,
# from what CHANGELOG.md's Unreleased section has that it didn't have at the last one:
#   a line that starts "**Breaking:**"  2.0.0
#   a line under Added                  1.2.0
#   anything else, or nothing           1.1.1
# Before the first tag such as v1.1.0 the last version is OwlLuna's 1.0.0, and everything unreleased is new. Given a file, writes
# the new lines there: the notes of the GitHub release.

import re
import sys

BREAKING = "**Breaking:**"
TAG = re.compile(r"v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)")
SECTION_END = re.compile(r"## \[|\[[^\]]+\]: ")


def unreleased(changelog):
    """The Unreleased section's lines by the heading they are under."""
    lines, heading, found = {}, "", False
    for line in changelog.splitlines():
        if line.startswith("## [Unreleased]"):
            found = True
        elif found and SECTION_END.match(line):
            break
        elif found and line.startswith("### "):
            heading = line[4:].strip()
        elif found and line.startswith("- "):
            lines.setdefault(heading, []).append(line[2:].strip())
        elif found and line.strip() and lines.get(heading):
            lines[heading][-1] += "\n" + line.rstrip()
    return lines


def next_version(last, before, now):
    """The version after the tag `last`, and what is new in it. `before` and `now` are the changelog then and now."""
    match = TAG.fullmatch(last)
    major, minor, patch = map(int, match.groups()) if match else (1, 0, 0)
    old = {line for lines in unreleased(before).values() for line in lines} if match else set()
    new = {}
    for heading, lines in unreleased(now).items():
        if fresh := [line for line in lines if line not in old]:
            new[heading] = fresh
    if any(line.startswith(BREAKING) for lines in new.values() for line in lines):
        version = (major + 1, 0, 0)
    elif new.get("Added"):
        version = (major, minor + 1, 0)
    else:
        version = (major, minor, patch + 1)
    return ".".join(map(str, version)), new


def notes(new):
    return "\n\n".join(f"### {heading}\n\n" + "\n".join(f"- {line}" for line in lines) for heading, lines in new.items())


def main():
    last = sys.argv[1]
    before = ""
    if TAG.fullmatch(last):
        with open(sys.argv[2], encoding="utf-8") as changelog:
            before = changelog.read()
    with open("CHANGELOG.md", encoding="utf-8") as changelog:
        version, new = next_version(last, before, changelog.read())
    if len(sys.argv) > 3:
        with open(sys.argv[3], "w", encoding="utf-8", newline="\n") as file:
            file.write((notes(new) or "Fixes and small changes.") + "\n")
    print(version)


if __name__ == "__main__":
    main()
