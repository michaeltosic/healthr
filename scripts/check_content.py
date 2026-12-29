#!/usr/bin/env python3
"""Reject common private material; a human must still review every change."""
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


def findings(text):
    return [label for label, pattern in PATTERNS.items() if pattern.search(text)]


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
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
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
