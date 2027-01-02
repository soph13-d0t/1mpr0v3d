#!/usr/bin/env python3
"""Check dmr.apk against .github/apk-policy.json before any test touches it.

The suite tests whatever APK is committed, so two things have to hold before a
green run means anything: the file is the one that was reviewed, and the gaps the
policy already knows about are still the same gaps. Run 53151986744 passed 10/10
on a debug-signed APK that ships no native libraries at all.

A check is FAIL when the artifact changed underneath the policy, WARN when it
matches a gap the policy records, OK otherwise. Exit is 1 on any FAIL.
"""
import fnmatch
import hashlib
import json
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def signer_of(apk):
    """Return (fingerprint, subject) of the v1 signature, or (None, reason)."""
    with zipfile.ZipFile(apk) as archive:
        blocks = [
            name
            for name in archive.namelist()
            if name.startswith("META-INF/") and name.upper().endswith((".RSA", ".DSA", ".EC"))
        ]
        if not blocks:
            return None, "no v1 signature block in the APK"
        pkcs7 = archive.read(blocks[0])
    try:
        cert = subprocess.run(
            ["openssl", "pkcs7", "-inform", "DER", "-print_certs"],
            input=pkcs7, capture_output=True, check=True,
        ).stdout
        text = subprocess.run(
            ["openssl", "x509", "-noout", "-subject", "-fingerprint", "-sha256"],
            input=cert, capture_output=True, check=True,
        ).stdout.decode()
    except (OSError, subprocess.CalledProcessError) as error:
        return None, f"openssl could not read {blocks[0]}: {error}"
    fingerprint = subject = ""
    for line in text.splitlines():
        if line.startswith("subject="):
            subject = line.split("=", 1)[1].strip()
        elif "Fingerprint=" in line:
            fingerprint = line.split("=", 1)[1].strip()
    return (fingerprint, subject), None


def native_libs(apk):
    """Map ABI -> sorted library names found under lib/."""
    found = {}
    with zipfile.ZipFile(apk) as archive:
        for name in archive.namelist():
            parts = name.split("/")
            if len(parts) == 3 and parts[0] == "lib" and parts[2].endswith(".so"):
                found.setdefault(parts[1], []).append(parts[2])
    return {abi: sorted(libs) for abi, libs in found.items()}


def main():
    apk_path = ROOT / "dmr.apk"
    policy_path = ROOT / ".github" / "apk-policy.json"
    report_path = ROOT / "out" / "apk-guard.md"

    policy = json.loads(policy_path.read_text())
    rows = []

    def add(state, check, detail):
        rows.append((state, check, detail))

    if not apk_path.is_file():
        add("FAIL", "apk present", "dmr.apk is missing (LFS pointer not pulled?)")
        return finish(rows, report_path)

    digest = sha256_of(apk_path)
    if digest == policy["sha256"]:
        add("OK", "apk digest", f"sha256 {digest}")
    else:
        add("FAIL", "apk digest",
            f"sha256 {digest} does not match the policy {policy['sha256']}; "
            "review the new build, then update .github/apk-policy.json")

    signer, problem = signer_of(apk_path)
    if signer is None:
        add("WARN", "signer", problem)
    else:
        fingerprint, subject = signer
        debug = "Android Debug" in subject
        if fingerprint != policy["signer_sha256"]:
            add("FAIL", "signer", f"{fingerprint} ({subject}) is not the pinned signer "
                                  f"{policy['signer_sha256']}")
        elif debug and not policy.get("allow_debug_signer"):
            add("FAIL", "signer", f"signed with the public Android Debug key ({fingerprint}); "
                                  "anyone can forge an update to this package")
        elif debug:
            add("WARN", "signer", f"public Android Debug key ({fingerprint}), accepted by policy")
        else:
            add("OK", "signer", f"{fingerprint} ({subject})")

    abis = native_libs(apk_path)
    if abis:
        add("OK", "native libs", ", ".join(f"{abi} ({len(libs)})" for abi, libs in sorted(abis.items())))
    else:
        add("WARN", "native libs", "the APK ships no lib/ directory")

    expected = policy.get("native_libs", {}).get("expected", {})
    mode = policy.get("native_libs", {}).get("mode", "warn")
    present = [lib for libs in abis.values() for lib in libs]
    for pattern, note in expected.items():
        matched = any(fnmatch.fnmatch(lib, pattern) for lib in present)
        if matched:
            add("OK", "native lib", f"{pattern} present")
        else:
            add("FAIL" if mode == "fail" else "WARN", "native lib",
                f"{pattern} absent: {note}")

    return finish(rows, report_path)


def finish(rows, report_path):
    failed = [row for row in rows if row[0] == "FAIL"]
    lines = ["# APK policy", "", "| Check | Result | Detail |", "|---|---|---|"]
    lines += [f"| {check} | {state} | {detail.replace('|', chr(92) + '|')} |"
              for state, check, detail in rows]
    lines += ["", f"{len(failed)} failure(s), "
                  f"{sum(1 for row in rows if row[0] == 'WARN')} warning(s).", ""]
    report = "\n".join(lines)

    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(report)
    print(report)
    for state, check, detail in failed:
        print(f"::error::{check}: {detail}")
    for state, check, detail in rows:
        if state == "WARN":
            print(f"::warning::{check}: {detail}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
