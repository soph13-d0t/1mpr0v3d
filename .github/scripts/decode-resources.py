"""Decode the XML resources of an APK whose resource paths were relocated.

Packers move the file-based resources out of res/ and rewrite the paths in
resources.arsc, so apktool decodes the values (strings, colors, ids) and nothing
else: dmr.apk keeps 2047 files in a random top-level directory and a single dummy
entry under res/. Every layout, xml/ preference and menu then reads as missing.

This walks the paths the resource table actually references, decodes each compiled
XML to text and writes it under --out, so the tree apktool could not reach stays
readable. Not every .xml under those paths is compiled XML: the packer also renames
PNGs to .xml, and one file is plain text already. Ten of the eleven "failed" files in
run 53190557728 were PNGs, so images are copied out under their real extension and
text XML is passed through. Anything else is named with the reason it failed instead
of only being counted.

Usage: decode-resources.py <resources.arsc> <unpacked-dir> <out-dir>
Exit: 0 when something was decoded (or nothing was relocated), 1 when relocated
resources were found but none could be decoded.
"""
import argparse
import logging
import os
import re
import sys

logging.disable(logging.CRITICAL)
try:
    # androguard logs through loguru, which logging.disable does not reach; run
    # 53175661891 spent 100k log lines on DEBUG records because of it
    from loguru import logger

    logger.remove()
except Exception:
    pass

# arsc stores these as MUTF-8 strings, but a repacked table may use UTF-16LE
PATH_RE = re.compile(r"[A-Za-z0-9_.\-]+/[A-Za-z0-9_./\-]+\.(?:xml|png|webp|jpg|jpeg|json|txt|html|js)")
KNOWN_DIRS = {"res", "assets", "lib", "META-INF", "kotlin", "unknown"}


def paths_from_table(arsc: bytes) -> set:
    found = set(PATH_RE.findall(arsc.decode("utf-8", "ignore")))
    found |= set(PATH_RE.findall(arsc.decode("utf-16-le", "ignore")))
    return found


def relocated_dirs(arsc_path: str, unpacked: str) -> set:
    with open(arsc_path, "rb") as fh:
        table = fh.read()
    dirs = {p.split("/", 1)[0] for p in paths_from_table(table)} - KNOWN_DIRS
    if dirs:
        return dirs
    # no usable paths in the table: fall back to what the archive actually holds
    return {
        name
        for name in os.listdir(unpacked)
        if os.path.isdir(os.path.join(unpacked, name))
        and name not in KNOWN_DIRS
        and any(f.endswith(".xml") for _, _, files in os.walk(os.path.join(unpacked, name)) for f in files)
    }


def decode(axml: bytes) -> str:
    from androguard.core.axml import AXMLPrinter

    return AXMLPrinter(axml).get_xml().decode("utf-8", "replace")


def image_extension(data: bytes) -> str:
    if data.startswith(b"\x89PNG"):
        return ".png"
    if data.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    if data.startswith(b"GIF8"):
        return ".gif"
    if data.startswith(b"RIFF") and data[8:12] == b"WEBP":
        return ".webp"
    if data.startswith(b"PK\x03\x04"):
        return ".zip"
    return ""


def is_text_xml(data: bytes) -> bool:
    head = data[:8]
    if head.startswith(b"\xef\xbb\xbf"):
        head = head[3:]
    return head.lstrip().startswith(b"<")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("arsc")
    ap.add_argument("unpacked")
    ap.add_argument("out")
    args = ap.parse_args()

    dirs = relocated_dirs(args.arsc, args.unpacked)
    if not dirs:
        print("resource paths: standard (nothing relocated)")
        return 0

    print("resource paths relocated: " + ", ".join(sorted(dirs)))
    decoded = 0
    passed = 0
    assets = 0
    failures = []
    for name in sorted(dirs):
        root = os.path.join(args.unpacked, name)
        for base, _, files in os.walk(root):
            for f in sorted(files):
                if not f.endswith(".xml"):
                    continue
                src = os.path.join(base, f)
                rel = os.path.relpath(src, args.unpacked)
                with open(src, "rb") as fh:
                    data = fh.read()

                extension = image_extension(data)
                if extension:
                    # the packer renamed images to .xml; a viewer needs the real suffix
                    dst = os.path.join(args.out, os.path.splitext(rel)[0] + extension)
                    os.makedirs(os.path.dirname(dst), exist_ok=True)
                    with open(dst, "wb") as fh:
                        fh.write(data)
                    assets += 1
                    print("copied " + rel + " as " + os.path.basename(dst))
                    continue

                if is_text_xml(data):
                    text = data.decode("utf-8", "replace")
                    passed += 1
                    print("plain " + rel)
                else:
                    try:
                        text = decode(data)
                    except Exception as exc:
                        failures.append((rel, "%s: %s" % (type(exc).__name__, exc)))
                        continue
                    decoded += 1
                    print("decoded " + rel)

                dst = os.path.join(args.out, rel)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                with open(dst, "w", encoding="utf-8") as fh:
                    fh.write(text)

    for rel, why in failures:
        print("failed " + rel + " (" + why + ")")
    print("decoded xml resources: %d (plain text: %d, images: %d, failed: %d)"
          % (decoded, passed, assets, len(failures)))
    return 0 if (decoded or passed or assets) else 1


if __name__ == "__main__":
    sys.exit(main())
