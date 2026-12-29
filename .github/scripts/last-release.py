#!/usr/bin/env python3
# Usage: gh release list --json tagName,isLatest | last-release.py. Prints the tag of the last release: the highest version, such
# as v1.2.0, or before there was one the release marked latest. Prints nothing if there is no release. Not simply the latest, as
# an old run that is run again can put that mark on its own.

import json
import re
import sys

TAG = re.compile(r"v(\d+)\.(\d+)\.(\d+)")


def last_release(releases):
    versions = [(tuple(map(int, match.groups())), match.group()) for r in releases if (match := TAG.fullmatch(r["tagName"]))]
    if versions:
        return max(versions)[1]
    return next((r["tagName"] for r in releases if r["isLatest"]), "")


if __name__ == "__main__":
    print(last_release(json.load(sys.stdin)))
