"""Find a tappable control in a uiautomator dump and print its centre as "x y".

Two callers: the first-run screens (a language picker, a permission prompt) block
every probe until they are dismissed, and the downloader waits for a tap before it
fetches anything - and only that fetch produces the Java-side TLS the tap can read.
Fixed coordinates are not stable across densities, so read them off the dump.

Usage: adb shell cat /sdcard/window_dump.xml | python3 ui-confirm.py [WORD ...]
Words replace the default list and their order is the preference: the first word
that matches wins. A word written as "=phrase" has to match the whole label, which
is how a caller asks for "use this folder" without also catching "New folder".
Prints nothing when no control matches, which the caller reports as a warning.

Dump queries, used to check that a grant landed on the folder the app asked for:
--state PHRASE (live/disabled/absent), --row LABEL (centre of a list row),
--folder (the folder the picker shows), --access-folder (the folder the SAF allow
dialog grants), --access-mismatch (the app's "granted X but Y is required" answer).
"""
import re
import sys
import xml.etree.ElementTree as ET

WORDS = ("start", "download", "ok", "yes", "continue", "save", "begin")
BOUNDS = re.compile(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]")
STRAY_AMP = re.compile(r"&(?!amp;|lt;|gt;|quot;|apos;|#\d+;|#x[0-9a-fA-F]+;)")
ALLOW_FOLDER = re.compile(r"access files in (.+?)\?", re.IGNORECASE)
ACCESS_MISMATCH = re.compile(
    r"Access to (.+?) directory was granted but access to (.+?) directory is required",
    re.IGNORECASE | re.DOTALL,
)


def load(xml):
    for candidate in (xml, STRAY_AMP.sub("&amp;", xml)):
        try:
            return ET.fromstring(candidate)
        except ET.ParseError:
            continue
    return None


def box_of(node):
    found = BOUNDS.search(node.get("bounds") or "")
    if not found:
        return None
    x1, y1, x2, y2 = (int(v) for v in found.groups())
    # uiautomator lists hidden twins of real controls with empty bounds; tapping one
    # is a tap on 0,0 that does nothing (run 52855552629)
    if x2 <= x1 or y2 <= y1:
        return None
    return x1, y1, x2, y2


def tappable(node):
    return node.get("clickable") == "true" and node.get("enabled") != "false"


def nearest_tappable(node, parents):
    # SAF puts a folder name on a TextView inside the row that handles the tap, so the
    # row - not the label - is what has to be tapped (run 52864591118 tapped the label
    # and the picker never left the folder list).
    current = parents.get(node)
    while current is not None:
        if tappable(current):
            return current
        current = parents.get(current)
    return None


def rank_of(label, words):
    low = label.lower().strip()
    tokens = re.findall(r"[a-z]+", low)
    for i, (word, kind) in enumerate(words):
        if kind == "word":
            if word in tokens:
                return i
        elif low == word:
            return i
    return None


def main(xml, words):
    root = load(xml)
    if root is None:
        return
    parents = {child: parent for parent in root.iter() for child in parent}
    best = None
    for node in root.iter():
        labels = [node.get(attr) for attr in ("text", "content-desc") if node.get(attr)]
        if not labels:
            continue
        label = " ".join(labels).strip()
        rank = rank_of(label, words)
        if rank is None:
            continue
        kind = words[rank][1]
        target = node if tappable(node) else None
        if target is None and kind != "word":
            target = nearest_tappable(node, parents)
            if target is None and kind == "exact":
                target = node
        # A loose word match has to land on something tappable itself, otherwise a
        # heading like "New download" is chosen over the button under it. "+phrase"
        # has no such fallback: a greyed-out button is not a target at all.
        if target is None:
            continue
        box = box_of(target) or box_of(node)
        if box is None:
            continue
        # Among equally good candidates the bigger one wins: a picker lists the folder
        # name both in the breadcrumb chip and in the row, and only the row navigates
        # (run 52902703914 tapped the chip at 878,387 and stayed put).
        area = (box[2] - box[0]) * (box[3] - box[1])
        score = (rank, 0 if tappable(node) else 1, -area, len(label))
        if best is None or score < best[0]:
            best = (score, box)
    if best:
        x1, y1, x2, y2 = best[1]
        print((x1 + x2) // 2, (y1 + y2) // 2)


def list_nodes(xml):
    """Print every node a tap could land on, for when a screen offers no known label."""
    root = load(xml)
    if root is None:
        print("(dump did not parse)")
        return
    for node in root.iter():
        if node.get("clickable") != "true" and not (node.get("text") or node.get("content-desc")):
            continue
        print(
            "text=%r desc=%r id=%s clickable=%s enabled=%s bounds=%s"
            % (
                (node.get("text") or "")[:40],
                (node.get("content-desc") or "")[:30],
                node.get("resource-id") or "-",
                node.get("clickable"),
                node.get("enabled"),
                node.get("bounds"),
            )
        )


def state_of(xml, phrase):
    """Report whether a control is live, drawn but disabled, or absent.

    A live button can still report empty bounds (run 52908000964: "USE THIS FOLDER",
    id=android:id/button1, bounds [0,0][0,0]), which no coordinate-based tap can use.
    """
    root = load(xml)
    if root is None:
        return "absent"
    parents = {child: parent for parent in root.iter() for child in parent}
    state = "absent"
    for node in root.iter():
        labels = [node.get(attr) for attr in ("text", "content-desc") if node.get(attr)]
        if not labels or " ".join(labels).strip().lower() != phrase:
            continue
        if tappable(node) or nearest_tappable(node, parents) is not None:
            return "live"
        state = "disabled"
    return state


def folder_of(xml):
    """Print the folder the picker is currently showing.

    The header ("FILES IN <NAME>") is what the picker calls the open directory; the
    last breadcrumb chip is the fallback for the layouts without one. DocumentsUI
    answers "create new folder" on a name that is taken with "<NAME> (1)", so the
    caller compares this against the folder the app asked for before granting.
    """
    root = load(xml)
    if root is None:
        return
    header = ""
    crumb = ""
    for node in root.iter():
        rid = node.get("resource-id") or ""
        text = (node.get("text") or "").strip()
        if not text:
            continue
        if rid.endswith("header_title") or text.upper().startswith("FILES IN "):
            header = text
        elif rid.endswith("breadcrumb_text"):
            crumb = text
    if header:
        print(re.sub(r"(?i)^files in ", "", header).strip())
    elif crumb:
        print(crumb)


def allow_folder_of(xml):
    """Print the folder the SAF allow dialog is granting: "Allow X to access files in Y?"."""
    root = load(xml)
    if root is None:
        return
    for node in root.iter():
        for label in (node.get("text"), node.get("content-desc")):
            if not label:
                continue
            found = ALLOW_FOLDER.search(label.strip())
            if found:
                print(found.group(1).strip())
                return


def access_mismatch_of(xml):
    """Print the app's own objection as "granted=<X> required=<Y>".

    err_access_to_x_was_granted_need_y_access: the app accepted a grant, found it is
    not the folder it needs, and asks again - which means the grant missed.
    """
    root = load(xml)
    if root is None:
        return
    for node in root.iter():
        for label in (node.get("text"), node.get("content-desc")):
            if not label:
                continue
            found = ACCESS_MISMATCH.search(label)
            if found:
                print("granted=%s required=%s" % (found.group(1).strip(), found.group(2).strip()))
                return


def area(box):
    return (box[2] - box[0]) * (box[3] - box[1])


def contains(outer, inner):
    return (outer[0] <= inner[0] and outer[1] <= inner[1]
            and outer[2] >= inner[2] and outer[3] >= inner[3])


def row_of(xml, label):
    """Print the centre of the list row that carries `label`.

    DocumentsUI puts the folder name on a TextView and reports the row, and every
    ancestor, as clickable="false" - it handles taps in the RecyclerView - so the row
    cannot be found through the clickable flag. It is the innermost ancestor that is
    larger than the label and still contains it.
    """
    root = load(xml)
    if root is None:
        return
    parents = {child: parent for parent in root.iter() for child in parent}
    want = label.strip().lower()
    for node in root.iter():
        labels = [node.get(attr) for attr in ("text", "content-desc") if node.get(attr)]
        if not labels or " ".join(labels).strip().lower() != want:
            continue
        box = box_of(node)
        if box is None:
            continue
        current = parents.get(node)
        while current is not None:
            outer = box_of(current)
            if outer is not None and contains(outer, box) and area(outer) > area(box):
                print((outer[0] + outer[2]) // 2, (outer[1] + outer[3]) // 2)
                return
            current = parents.get(current)
        print((box[0] + box[2]) // 2, (box[1] + box[3]) // 2)
        return


def from_argv(argv):
    # "=phrase" has to match the whole label; "+phrase" additionally has to be live,
    # which is how a caller says "only tap USE THIS FOLDER once it is enabled".
    words = []
    for arg in argv:
        if arg.startswith("="):
            words.append((arg[1:].strip().lower(), "exact"))
        elif arg.startswith("+"):
            words.append((arg[1:].strip().lower(), "live"))
        else:
            words.append((arg.strip().lower(), "word"))
    return words or [(w, "word") for w in WORDS]


if __name__ == "__main__":
    args = sys.argv[1:]
    if args == ["--list"]:
        list_nodes(sys.stdin.read())
    elif len(args) == 2 and args[0] == "--state":
        print(state_of(sys.stdin.read(), args[1].strip().lower()))
    elif len(args) == 2 and args[0] == "--row":
        row_of(sys.stdin.read(), args[1])
    elif args == ["--folder"]:
        folder_of(sys.stdin.read())
    elif args == ["--access-folder"]:
        allow_folder_of(sys.stdin.read())
    elif args == ["--access-mismatch"]:
        access_mismatch_of(sys.stdin.read())
    else:
        main(sys.stdin.read(), from_argv(args))
