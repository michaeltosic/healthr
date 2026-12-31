#!/usr/bin/env python3
"""Reject common private material; a human must still review every change."""
import hashlib
import re
import subprocess
import sys
from pathlib import Path

PATTERNS = {
    "private key": re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
    "access token": re.compile(r"(?:ghp_|github_pat_|sk_live_)[A-Za-z0-9_]{12,}"),
    "email address": re.compile(r"\b[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}\b"),
    "IP address": re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b"),
    "web address": re.compile(r"https?://[^\s\"']+"),
    "postal address": re.compile(r"\b\d{1,5}\s+[A-Z][a-z]+\s+(?:Street|Road|Avenue|Lane|Drive|St|Rd|Ave)\b"),
    "name field": re.compile(r'(?i)\b(?:patient|person|full)[_ -]?name\s*[:=]\s*["\'][^"\']+["\']'),
    "health record": re.compile(r'(?i)\b(?:patient[_ -]?id|medical[_ -]?record|date[_ -]?of[_ -]?birth)\s*[:=]\s*["\']?\w'),
}

# Files whose exact bytes have been manually reviewed and approved.
# Keys are posix paths relative to the repository root; values are SHA-256 digests.
REVIEWED = {
    "healthr/SampleMeal.jpg": "7ed2ea8fdcf97e8d0264580bb785b1893ad14020a30fb21b73739e58f0429454",
    "healthr/Assets.xcassets/AppIcon.appiconset/icon.png": "c829d203b5155ea14c79f67a366de25e809498d5eeddcdce9cff017848b02c8f",
    "licenses/Health-Nutrition-Apache-2.0.txt": "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
}

# The project's own public address, which the app sends as its contact and the install guide names.
# Only this exact repository passes, not a page below it or another one with a longer name.
PROJECT_ADDRESS = re.compile(re.escape("https://github.com/michaeltosic/healthr") + r"(?:\.git)?(?![\w/?#-]|\.\w)")


def findings(text):
    text = PROJECT_ADDRESS.sub("", text)
    return [label for label, pattern in PATTERNS.items() if pattern.search(text)]


def reviewed(path, data):
    """True only when these exact bytes match the reviewed hash for this path."""
    expected = REVIEWED.get(Path(path).as_posix())
    if expected is None:
        return False
    return hashlib.sha256(data).hexdigest() == expected


def main():
    files = subprocess.check_output(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"]
    ).split(b"\0")
    errors = []
    for item in filter(None, files):
        path = Path(item.decode())
        if not path.is_file():
            continue
        try:
            data = path.read_bytes()
        except OSError:
            errors.append(f"{path}: binary or unreadable file requires review")
            continue
        if reviewed(path, data):
            continue
        try:
            text = data.decode("utf-8")
        except UnicodeDecodeError:
            errors.append(f"{path}: binary or unreadable file requires review")
            continue
        for label in findings(text):
            errors.append(f"{path}: {label}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Content check passed; manual privacy review is still required.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
