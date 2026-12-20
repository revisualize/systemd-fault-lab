#!/usr/bin/env python3
"""
content_policy.py, Revision 1, December 2026, for systemd-fault-lab (falls back to a directory walk outside git;
the product-name rule is not here: a list of names to keep out
would itself name them, so that check runs before publication instead)

Checks every tracked text file against the publishing rules for this
repository and prints each problem with its file and line. Exit 0 when
there are none, 1 when there are, 2 when no text file could be checked.

Rules:
  1. UTF-8, LF line endings, a newline at the end.
  2. No em or en dashes.
  3. Scripts are documented and run as `bash name.sh`, never `./name.sh`:
     an upload through the GitHub web page drops the executable bit.
  4. "server" or "host", never "node", for a machine.
"""

import os
import re
import subprocess
import sys

DASHES = re.compile("[\u2013\u2014]")
DOT_SLASH_RUN = re.compile(r"(?<![\w/.])\./[\w./-]+\.sh\b")
NODE_WORD = re.compile(r"\bnodes?\b", re.IGNORECASE)
TEXT_SUFFIXES = (".sh", ".md", ".yml", ".yaml", ".json", ".py", ".html", ".txt")
SELF = ".github/scripts/content_policy.py"


def tracked_files():
    """Files git tracks; outside a git checkout, every file under the
    current directory except .git, so the check also runs on a copy that
    was never cloned."""
    try:
        listing = subprocess.run(["git", "ls-files", "-z"], check=True, capture_output=True).stdout
        return [name for name in listing.decode("utf-8").split("\0") if name]
    except (OSError, subprocess.CalledProcessError):
        pass
    found = []
    for directory, subdirectories, names in os.walk("."):
        subdirectories[:] = [name for name in subdirectories if name != ".git"]
        for name in names:
            found.append(os.path.relpath(os.path.join(directory, name), "."))
    if not found:
        print("no files found to check")
        sys.exit(2)
    return sorted(found)


def is_text(path):
    return path.endswith(TEXT_SUFFIXES) or path.startswith("test/stubs/") or path in ("LICENSE",)


def main():
    problems = []
    checked = 0
    for path in tracked_files():
        if not is_text(path):
            continue
        checked += 1
        raw = open(path, "rb").read()
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            problems.append(f"{path}: not UTF-8")
            continue
        if b"\r" in raw:
            problems.append(f"{path}: carriage return found; use LF line endings")
        if raw and not raw.endswith(b"\n"):
            problems.append(f"{path}: no newline at the end")
        if path == SELF:
            continue
        for number, line in enumerate(text.split("\n"), start=1):
            if DASHES.search(line):
                problems.append(f"{path}:{number}: em or en dash")
            if DOT_SLASH_RUN.search(line):
                problems.append(f"{path}:{number}: run scripts as bash name.sh: {line.strip()}")
            if NODE_WORD.search(line):
                problems.append(f"{path}:{number}: say server or host: {line.strip()}")
    for problem in problems:
        print(problem)
    if checked == 0:
        print("content policy: no text file was checked")
        return 2
    print(f"content policy: {len(problems)} problem(s) in {checked} file(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
