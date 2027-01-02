"""Print the activities a UI test needs, read from an apktool-decoded manifest.

Usage: ui-targets.py <AndroidManifest.xml> [package]

Prints key=value lines - launcher, deeplink, settings, download - and omits a key
when the APK has no suitable activity, which the caller reports as a warning.
Ranking matters because apktool does not preserve manifest order: a build with
both "SettingsActivity" and a per-site screen has to resolve to the former.
"""
import re
import sys
import xml.etree.ElementTree as ET

NS = "{http://schemas.android.com/apk/res/android}"
# A scheme an app never claims for its own screens. A VIEW filter offering only
# these is the in-app browser, not a hand-off target for a download.
BUILTIN_SCHEMES = ("http", "https", "content", "file", "about", "javascript", "data")
PER_SITE = re.compile(r"website|site|shortcut|tile|theme|source|filter|list", re.I)
LAUNCHERISH = re.compile(r"browser|main|web|launcher", re.I)
# Screens an app hangs off a link but that are not its browser: a theme preview, a
# share target, a settings deep link.
SIDESCREEN = re.compile(r"theme|preview|settings|share|help|about|shortcut|tile", re.I)


def resolve(name, package):
    if name.startswith("."):
        return package + name
    if "." not in name:
        return package + "." + name
    return name


def last_segment(name):
    return name.rsplit(".", 1)[-1]


def settings_rank(name):
    last = last_segment(name)
    if last == "SettingsActivity":
        return 0
    if re.search(r"settings|preference", last, re.I):
        return 2 if PER_SITE.search(last) else 1
    return None


def download_rank(name):
    return 0 if re.search(r"download|dlmanager", last_segment(name), re.I) else 1


def component_enabled(node):
    # A disabled component is not installed, so am reports "does not exist" for it
    # even though the manifest still lists it.
    return node.get(NS + "enabled") != "false"


def launcher_rank(tag, name):
    # A real activity and a disabled alias can both claim MAIN/LAUNCHER, and only a
    # real one is guaranteed to exist at runtime.
    rank = 0 if tag == "activity" else 2
    return rank if LAUNCHERISH.search(name) else rank + 1


def deeplink_rank(name, hosts):
    rank = 4 if SIDESCREEN.search(name) else 0
    # A host filter is a per-site screen; the app's own browser has none.
    return rank + 2 if hosts else rank


def better(current, rank, name):
    return (rank, name) if current is None or rank < current[0] else current


def main(path, package=""):
    root = ET.parse(path).getroot()
    package = package or root.get("package") or ""
    app = root.find("application")
    if app is None:
        return

    launcher = deeplink = None
    settings = download = None
    for tag in ("activity", "activity-alias"):
        for act in app.findall(tag):
            if not component_enabled(act):
                continue
            name = resolve(act.get(NS + "name") or "", package)
            exported = act.get(NS + "exported") == "true"
            rank = settings_rank(name)
            if rank is not None:
                settings = better(settings, rank, name)
            for intent_filter in act.findall("intent-filter"):
                actions = {a.get(NS + "name") for a in intent_filter.findall("action")}
                categories = {c.get(NS + "name") for c in intent_filter.findall("category")}
                data = intent_filter.findall("data")
                schemes = [d.get(NS + "scheme") for d in data if d.get(NS + "scheme")]
                if "android.intent.action.MAIN" in actions and \
                        "android.intent.category.LAUNCHER" in categories:
                    launcher = better(launcher, launcher_rank(tag, name), name)
                if "android.intent.action.VIEW" not in actions:
                    continue
                if exported and any(s not in BUILTIN_SCHEMES for s in schemes):
                    download = better(download, download_rank(name), name)
                if not any(s in ("http", "https") for s in schemes):
                    continue
                hosts = [d.get(NS + "host") for d in data if d.get(NS + "host")]
                deeplink = better(deeplink, deeplink_rank(name, hosts), name)

    for key, value in (
        ("launcher", launcher and launcher[1]),
        ("deeplink", deeplink and deeplink[1]),
        ("settings", settings and settings[1]),
        ("download", download and download[1]),
    ):
        if value:
            print("%s=%s" % (key, value))


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: ui-targets.py <AndroidManifest.xml> [package]")
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "")
