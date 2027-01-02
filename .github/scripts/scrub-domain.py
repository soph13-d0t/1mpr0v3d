"""Replace the vendor domain in every artefact file, text or binary, then verify.

The static pass sweeps only text extensions, which leaves the domain inside the dex
string pool and inside compiled XML resources: run 53156513647 uploaded 26 raw
occurrences (classes.dex, classes3.dex and one relocated .xml) even though the job
log and the extracted string dumps were clean.

dex string data is length-prefixed MUTF-8 and a compiled XML string pool stores its
own offsets, so the replacement has to be byte-for-byte the same length. Anything
that still matches afterwards fails the step: an artefact that ships the domain is
worse than a missing artefact.

Usage: scrub-domain.py --needle <domain> --replacement <same-length-token> PATH...
"""
import argparse
import hashlib
import os
import re
import sys
import zlib


def fix_dex(data: bytes) -> bytes:
    """Rewrite the checksum and signature a dex header carries over its own bytes."""
    if not data.startswith(b"dex\n") or len(data) < 112:
        return data
    body = bytearray(data)
    body[12:32] = hashlib.sha1(bytes(body[32:])).digest()
    body[8:12] = zlib.adler32(bytes(body[12:])).to_bytes(4, "little")
    return bytes(body)


def files(paths):
    for path in paths:
        if os.path.isfile(path):
            yield path
        for base, _, names in os.walk(path):
            for name in names:
                yield os.path.join(base, name)


def replace(data: bytes, pattern, replacement: bytes):
    return pattern.sub(replacement, data)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--needle", required=True)
    ap.add_argument("--replacement", required=True)
    ap.add_argument("paths", nargs="+")
    args = ap.parse_args()

    needle = args.needle.encode()
    replacement = args.replacement.encode()
    if len(replacement) != len(needle):
        # keep the length invariant instead of failing on a changed domain
        replacement = (replacement + b"." * len(needle))[: len(needle)]
        print("::warning::replacement padded to %d bytes" % len(needle))
    pattern = re.compile(re.escape(needle), re.IGNORECASE)

    scrubbed = {}
    scanned = 0
    for path in files(args.paths):
        try:
            with open(path, "rb") as fh:
                data = fh.read()
        except OSError:
            continue
        scanned += 1
        hits = len(pattern.findall(data))
        if not hits:
            continue
        with open(path, "wb") as fh:
            fh.write(fix_dex(replace(data, pattern, replacement)))
        scrubbed[path] = hits

    for path, hits in sorted(scrubbed.items()):
        print("scrubbed %d occurrence(s) in %s" % (hits, path))
    print("scrubbed occurrences: %d in %d file(s)" % (sum(scrubbed.values()), len(scrubbed)))

    if scanned == 0:
        print("::warning::nothing to scrub: no artefact file under " + " ".join(args.paths))
        return 0

    remaining = {}
    for path in files(args.paths):
        try:
            with open(path, "rb") as fh:
                hits = len(pattern.findall(fh.read()))
        except OSError:
            continue
        if hits:
            remaining[path] = hits
    if remaining:
        for path, hits in sorted(remaining.items()):
            print("::error::%d occurrence(s) survived in %s" % (hits, path))
        print("::error::artefact still contains the vendor domain")
        return 1
    print("verified: no occurrence of the vendor domain remains")
    return 0


if __name__ == "__main__":
    sys.exit(main())
