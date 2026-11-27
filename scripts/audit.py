#!/usr/bin/env python3
"""audit.py - Automated privacy, secret, and hygiene audit before publishing.

SPDX-License-Identifier: MIT
Copyright (c) 2026 Jo-ReverseLab
"""
import os
import re
import sys
from pathlib import Path

SKIP_DIRS = {".git", "build", "dist", "__pycache__", ".build"}

FORBIDDEN_EXTENSIONS = {
    ".bin", ".jar", ".pem", ".key", ".p12", ".pfx", ".dmg", ".zip", ".tar", ".gz",
    ".dylib", ".so", ".a", ".o", ".icns",
}

SECRET_PATTERNS = [
    ("GitHub token", re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b")),
    ("GitHub fine-grained PAT", re.compile(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b")),
    ("AWS access key", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("Private key block", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("Generic API secret", re.compile(r"(?i)(?:api_key|secret_key|password|passwd|token)\s*[:=]\s*['\"][^'\"]{6,}['\"]")),
]

PRIVACY_PATTERNS = [
    ("Local macOS user path", re.compile(r"/Users/[A-Za-z0-9._-]+/")),
    ("Local Linux home path", re.compile(r"/home/[A-Za-z0-9._-]+/")),
    ("Private LAN IPv4 (192.168.x.x)", re.compile(r"\b192\.168\.\d{1,3}\.\d{1,3}\b")),
    ("Private LAN IPv4 (10.x.x.x)", re.compile(r"\b10\.\d{1,3}\.\d{1,3}\.\d{1,3}\b")),
    ("Internal customer/project term", re.compile(r"(?i)\b(?:REDACTED|REDACTED|REDACTED|REDACTED|REDACTED)\b")),
    ("Personal email address", re.compile(r"[A-Za-z0-9._%+-]+@(?!users\.noreply\.github\.com|example\.com)[A-Za-z0-9.-]+\.[A-Za-z]{2,}")),
    ("Unresolved TODO/FIXME", re.compile(r"\b(?:TODO|FIXME|XXX)\b")),
]

ALLOWED_MEDIA_DIR = "docs/images/"
ALLOWED_MEDIA_EXTENSIONS = {".png", ".jpg", ".jpeg", ".gif"}

MACH_O_MAGICS = {
    b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf",
    b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
}


def is_mach_o(path: Path) -> bool:
    try:
        with path.open("rb") as f:
            head = f.read(4)
        return head in MACH_O_MAGICS
    except OSError:
        return False


def audit(root: Path) -> int:
    findings = []
    scanned = 0

    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
        for fname in filenames:
            fpath = Path(dirpath) / fname
            rel = fpath.relative_to(root).as_posix()

            # Skip self so regex definitions do not trigger false positives
            if rel == "scripts/audit.py":
                continue

            scanned += 1

            if fname == ".DS_Store" or fname.startswith(".env"):
                findings.append(f"[HYGIENE] Stray local file: {rel}")

            # Documentation screenshots are the only binaries allowed in the repo.
            if rel.startswith(ALLOWED_MEDIA_DIR) and fpath.suffix.lower() in ALLOWED_MEDIA_EXTENSIONS:
                continue

            if fpath.suffix.lower() in FORBIDDEN_EXTENSIONS:
                findings.append(f"[BINARY/FORBIDDEN] Disallowed extension: {rel}")
                continue

            if is_mach_o(fpath):
                findings.append(f"[BINARY] Compiled Mach-O executable found outside build/: {rel}")
                continue

            try:
                text = fpath.read_text(encoding="utf-8")
            except (UnicodeDecodeError, OSError):
                findings.append(f"[BINARY] Non-UTF8 file found: {rel}")
                continue

            for lineno, line in enumerate(text.splitlines(), start=1):
                for label, pattern in SECRET_PATTERNS:
                    if pattern.search(line):
                        findings.append(f"[SECRET] {label} at {rel}:{lineno}")
                for label, pattern in PRIVACY_PATTERNS:
                    if pattern.search(line):
                        findings.append(f"[PRIVACY] {label} at {rel}:{lineno}: {line.strip()[:80]}")

    print(f"Audited {scanned} files in {root.resolve()}")
    if findings:
        print(f"FAILED: {len(findings)} finding(s):")
        for item in findings:
            print(f"  - {item}")
        return 1

    print("PASSED: No secrets, private paths, customer data, or stray binaries detected.")
    return 0


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(".")
    sys.exit(audit(target))
