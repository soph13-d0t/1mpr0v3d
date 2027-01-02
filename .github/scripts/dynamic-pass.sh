#!/usr/bin/env bash
# Runs inside reactivecircus/android-emulator-runner. That action executes each
# line of its `script` input as a separate `sh -c`, so state such as `cd` and
# variables does not survive between lines. Keeping the logic in this file gives
# us normal shell semantics.
set -eu

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

# The folder the app demands under Download; it is pre-created so the picker only has
# to enter an existing row. Override it for a different build.
SAF_FOLDER="${SAF_FOLDER:-1DMP}"
# Set when the folder grant succeeds: the intent that opened the picker is spent by
# then, so the download has to be asked for again (run 52903754194 ended on the
# download list with every counter at 0).
# The app embeds its vendor's domain; this repo does not repeat it. Every dump goes
# through one filter that keeps the rest of the line intact (case-insensitive). The
# pattern is assembled at runtime so neither this file nor the job log spells it out.
redact() {
  local d="apps""2sd"".info"
  sed -E "s#(https?://)?(www\.)?${d}#[redacted]#gI"
}

SAF_GRANTED=0
# A file that exists: the downloader reports "Error: File not found on server" for a
# URL that 404s (run 52909116924) and never reaches the transfer, so the probe points
# at this repository instead of a made-up name.
PROBE_URL="https://raw.githubusercontent.com/soph13-d0t/1mpr0v3d/main/.github/scripts/hook.js"

mkdir -p out/dynamic
cd out/dynamic
cp ../../dmr.apk .

timeout 120 adb wait-for-device
adb root || true
timeout 120 adb wait-for-device
adb shell whoami || true

FRIDA_VER=$(frida --version)
echo "frida client: $FRIDA_VER"
curl -fsSL -o frida-server.xz \
  "https://github.com/frida/frida/releases/download/${FRIDA_VER}/frida-server-${FRIDA_VER}-android-x86_64.xz"
unxz -f frida-server.xz
adb push frida-server /data/local/tmp/frida-server
adb shell chmod 755 /data/local/tmp/frida-server
adb shell "/data/local/tmp/frida-server >/dev/null 2>&1 &"

for _ in $(seq 1 15); do
  if frida-ps -U >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
if ! frida-ps -U >/dev/null 2>&1; then
  echo "::error::frida-server did not start on the emulator"
  exit 1
fi
frida-ps -U | head -30 || true

adb install -r dmr.apk

# A provided package may not match the APK; only trust it if it is installed.
if [ -n "${PKG:-}" ] && ! adb shell pm list packages | tr -d '\r' | grep -qx "package:$PKG"; then
  echo "::warning::package '$PKG' not installed; auto-detecting from APK"
  PKG=""
fi
if [ -z "${PKG:-}" ]; then
  PKG=$(aapt dump badging dmr.apk | sed -n "s/.*package: name='\([^']*\)'.*/\1/p")
fi
if [ -z "${PKG:-}" ]; then
  PKG=$(adb shell pm list packages | tr -d '\r' | sed 's/package://' | head -1)
fi
if [ -z "${PKG:-}" ]; then
  echo "::error::could not determine the package name"
  exit 1
fi
if ! adb shell pm list packages | tr -d '\r' | grep -qx "package:$PKG"; then
  echo "::error::package '$PKG' is not installed"
  exit 1
fi
echo "testing package: $PKG"
echo "$PKG" > package.txt

cp "$ROOT/.github/scripts/hook.js" hook.js

# A bare VIEW intent lands on ResolverActivity when several apps claim http/https
# (run 52698693932: the chooser took focus and no page ever loaded), so aim the
# intent at this app's own deep-link activity, read from the static pass. The same
# pass names a settings screen, which is where apps fetch filter lists and run
# update checks - Java-side traffic the TLS tap can actually decrypt.
# The script sits in out/dynamic by now, hence the absolute path.
if [ -f "$ROOT/out/static/apktool_src/AndroidManifest.xml" ]; then
  echo "static manifest: present"
else
  echo "::warning::no static manifest at $ROOT/out/static/apktool_src/AndroidManifest.xml"
fi
TARGETS=$(MANIFEST_PATH="$ROOT/out/static/apktool_src/AndroidManifest.xml" python3 - <<'MANIFEST' 2>/dev/null || true
import os
import re
import xml.etree.ElementTree as ET
ns = "{http://schemas.android.com/apk/res/android}"
path = os.environ["MANIFEST_PATH"]
try:
    root = ET.parse(path).getroot()
except (OSError, ET.ParseError):
    raise SystemExit
app = root.find("application")
if app is None:
    raise SystemExit
generic, specific, settings, download = None, None, None, None
# apktool does not preserve manifest order, so rank the candidates instead of
# taking the first hit: "*SettingsActivity" first, per-site and tile screens last.
def settings_rank(name):
    last = name.rsplit(".", 1)[-1]
    if last == "SettingsActivity":
        return 0
    if re.search(r"settings|preference", last, re.I):
        if re.search(r"website|site|shortcut|tile|theme|source|filter|list", last, re.I):
            return 2
        return 1
    return None
# An exported activity that answers VIEW on a scheme of its own is the app's
# hand-off target for its own features - the downloader, here. It fetches over
# Java HTTP, which is the only traffic the TLS tap can decrypt.
def download_rank(name):
    return 0 if re.search(r"download|dlmanager", name.rsplit(".", 1)[-1], re.I) else 1
builtin = ("http", "https", "content", "file", "about", "javascript", "data")
for act in app.findall("activity"):
    name = act.get(ns + "name") or ""
    rank = settings_rank(name)
    if rank is not None and (settings is None or rank < settings[0]):
        settings = (rank, name)
    for f in act.findall("intent-filter"):
        actions = [a.get(ns + "name") for a in f.findall("action")]
        if "android.intent.action.VIEW" not in actions:
            continue
        data = f.findall("data")
        schemes = [d.get(ns + "scheme") for d in data]
        custom = [s for s in schemes if s and s not in builtin]
        if custom and act.get(ns + "exported") == "true":
            rank = download_rank(name)
            if download is None or rank < download[0]:
                download = (rank, name)
        if not any(s in ("http", "https") for s in schemes if s):
            continue
        if any(d.get(ns + "host") for d in data):
            specific = specific or name
        else:
            generic = generic or name
# a filter without a host restriction is the browser itself, not a preview screen
deeplink = generic or specific
if deeplink:
    print("deeplink=" + deeplink)
if settings:
    print("settings=" + settings[1])
if download:
    print("download=" + download[1])
MANIFEST
)
DEEPLINK_ACT=$(printf '%s\n' "$TARGETS" | sed -n 's/^deeplink=//p')
SETTINGS_ACT=$(printf '%s\n' "$TARGETS" | sed -n 's/^settings=//p')
DOWNLOAD_ACT=$(printf '%s\n' "$TARGETS" | sed -n 's/^download=//p')
if [ -n "$DEEPLINK_ACT" ]; then
  case "$DEEPLINK_ACT" in
    .*) DEEPLINK_ACT="$PKG$DEEPLINK_ACT" ;;
  esac
  echo "deep-link activity: $DEEPLINK_ACT"
else
  echo "::warning::no VIEW activity in the manifest, falling back to an implicit intent"
fi
if [ -n "$SETTINGS_ACT" ]; then
  case "$SETTINGS_ACT" in
    .*) SETTINGS_ACT="$PKG$SETTINGS_ACT" ;;
  esac
  echo "settings activity: $SETTINGS_ACT"
fi
if [ -n "$DOWNLOAD_ACT" ]; then
  case "$DOWNLOAD_ACT" in
    .*) DOWNLOAD_ACT="$PKG$DOWNLOAD_ACT" ;;
  esac
  echo "download activity: $DOWNLOAD_ACT"
fi

# console.log goes to stdout — redirect, don't use -o
# frida -U -f instruments the main process only. This app runs its downloader in
# android:process=":DownloadService" and its update check in ":CheckAppVersion", so
# run 53156513647 fetched 19.7KB with every tap at zero. frida-attach.py attaches to
# the app once it is up (a script loaded before ART exists never sees a Java bridge)
# and gates the spawns, so every process of the app gets the same hooks.
#
# The proxy is the backstop for stacks the taps do not cover: the app's
# network_security_config trusts user CAs and allows cleartext, so everything it
# sends is readable at 10.0.2.2 no matter which process or TLS library sends it.
MITM_PORT="${MITM_PORT:-8080}"
MITM_LOG="$PWD/mitm.log"
MITM_FLOWS="$PWD/mitm.flows"
MPID=""

start_proxy() {
  if ! command -v mitmdump >/dev/null 2>&1; then
    echo "::warning::mitmdump not on PATH; proxy capture disabled"
    return 1
  fi
  cat > mitm-addon.py <<'ADDON'
import os
import re

from mitmproxy import http

# mitm.flows is dropped once it passes 5MB, and the startup burst is 8MB of filter
# lists, so run 53190557728 shipped no response content at all. Keep the responses
# small enough to read - the app's own filter list is 3KB - and index them.
BODIES = "bodies"
MAX_BODY = 256 * 1024
MAX_FILES = 25
kept = 0


def response(flow: http.HTTPFlow) -> None:
    global kept
    body = flow.response.raw_content or b""
    print("%s %s -> %s %dB" % (flow.request.method, flow.request.pretty_url,
                               flow.response.status_code, len(body)), flush=True)
    if not body or len(body) > MAX_BODY or kept >= MAX_FILES:
        return
    kept += 1
    path = re.sub(r"[^A-Za-z0-9._-]+", "-", flow.request.path.split("?")[0]).strip("-")[:48]
    name = "%03d-%s" % (kept, path or "root")
    os.makedirs(BODIES, exist_ok=True)
    with open(os.path.join(BODIES, name), "wb") as fh:
        fh.write(body)
    with open(os.path.join(BODIES, "index.txt"), "a", encoding="utf-8") as fh:
        fh.write("%s\t%s %s -> %s\n" % (name, flow.request.method,
                                        flow.request.pretty_url, flow.response.status_code))
ADDON
  mitmdump -q -p "$MITM_PORT" --set confdir="$HOME/.mitmproxy" \
    --set stream_large_bodies=5m -s mitm-addon.py -w "$MITM_FLOWS" >"$MITM_LOG" 2>&1 &
  MPID=$!
  for _ in $(seq 1 20); do
    [ -s "$HOME/.mitmproxy/mitmproxy-ca-cert.pem" ] && break
    sleep 1
  done
  if [ ! -s "$HOME/.mitmproxy/mitmproxy-ca-cert.pem" ]; then
    echo "::warning::mitmproxy created no CA; proxy capture disabled"
    kill "$MPID" 2>/dev/null || true
    MPID=""
    return 1
  fi
  HASH=$(openssl x509 -inform PEM -subject_hash_old \
    -in "$HOME/.mitmproxy/mitmproxy-ca-cert.pem" | head -1)
  adb push "$HOME/.mitmproxy/mitmproxy-ca-cert.pem" /data/local/tmp/mitm.pem >/dev/null 2>&1 || true
  # the frida stage rooted the emulator; a user-store CA is enough because the app
  # trusts "user" certificates
  adb shell "mkdir -p /data/misc/user/0/cacerts-added &&
    cp /data/local/tmp/mitm.pem /data/misc/user/0/cacerts-added/${HASH}.0 &&
    chmod 644 /data/misc/user/0/cacerts-added/${HASH}.0 &&
    chown system:system /data/misc/user/0/cacerts-added/${HASH}.0" >/dev/null 2>&1 || true
  adb shell settings put global http_proxy "10.0.2.2:$MITM_PORT" >/dev/null 2>&1 || true
  echo "proxy capture: 10.0.2.2:$MITM_PORT (CA ${HASH}.0)"
  return 0
}

stop_proxy() {
  adb shell settings delete global http_proxy >/dev/null 2>&1 || true
  if [ -n "$MPID" ]; then
    kill "$MPID" 2>/dev/null || true
    wait "$MPID" 2>/dev/null || true
    MPID=""
  fi
  echo "=== proxied flows ==="
  echo "  flows: $(grep -cE ' -> ' "$MITM_LOG" 2>/dev/null || echo 0)"
  head -40 "$MITM_LOG" 2>/dev/null | redact || true
}

start_proxy || true
python3 "$ROOT/.github/scripts/frida-attach.py" --package "$PKG" --script hook.js --wait 300 > frida.log 2>&1 &
FPID=$!
sleep 3
if ! kill -0 "$FPID" 2>/dev/null; then
  echo "::error::Frida exited during startup"
  head -100 frida.log | redact || true
  exit 1
fi
sleep 15
# drive traffic: foreground the app, then hand it URLs and scroll the page.
# am output is kept: a silent "Activity not started" is exactly the failure seen
# when the app was alive but never asked to load anything.
probe() {
  label="$1"
  url="$2"
  mime="${3:-}"
  echo "--- probe $label: $url${mime:+ ($mime)} ---"
  mime_arg=""
  if [ -n "$mime" ]; then
    mime_arg="-t $mime"
  fi
  target_arg=""
  if [ -n "$DEEPLINK_ACT" ]; then
    target_arg="-n $PKG/$DEEPLINK_ACT"
  fi
  # mime_arg and target_arg are split on purpose: am needs them as separate argv
  adb shell am start $target_arg -a android.intent.action.VIEW -d "$url" $mime_arg 2>&1 | tr -d '\r' || true
  sleep 8
}

app_alive() {
  adb shell ps -A 2>/dev/null | tr -d '\r' | grep -qF "$PKG"
}

dump_screen() {
  adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null 2>&1 || true
  dump=$(adb shell cat /sdcard/window_dump.xml 2>/dev/null | tr -d '\r' || true)
}

# Words are preference ordered; "=phrase" has to match the whole label.
find_control() {
  printf '%s' "$dump" | python3 "$ROOT/.github/scripts/ui-confirm.py" "$@" 2>/dev/null || true
}

tap_at() {
  echo "--- tapping $1 ---"
  adb shell input tap $1 2>&1 | tr -d '\r' || true
}

# The app asks for a download folder on first run and opens the SAF picker, whose root
# cannot be used ("Can't use this folder"), so a subfolder has to be created and picked.
# Until that is answered every later probe lands behind the picker (run 52854194336:
# zero network events, the page never came to the front).
# DocumentsUI sometimes reports its confirm button with empty bounds (run 52908000964:
# "USE THIS FOLDER", id=android:id/button1, bounds [0,0][0,0]), so the bar has to be
# tapped by position: centre width, just above the navigation bar.
tap_bottom_bar() {
  size=$(adb shell wm size 2>/dev/null | tr -d '\r' | sed -n 's/.*: \([0-9]*\)x\([0-9]*\).*/\1 \2/p' | head -1 || true)
  case "$size" in
    "") return 1 ;;
  esac
  width=${size%% *}
  height=${size##* }
  tap_at "$((width / 2)) $((height * 915 / 1000))"
  sleep 5
}

# An emulator ANR dialog sits above everything, so no probe can be seen through it
# (run 52910216812: "Pixel Launcher isn't responding" covered the downloader).
dismiss_anr() {
  dump_screen
  case "$dump" in
    *"isn't responding"*|*"is not responding"*)
      echo "--- an app is not responding, telling it to wait ---"
      if ! tap_when_ready "=wait"; then
        tap_when_ready "=close app" || true
      fi
      sleep 3
      ;;
  esac
}

# The picker rebuilds its button bar after every navigation, so a dump taken
# mid-transition has no such button (run 52863317496 lost "USE THIS FOLDER" that way).
tap_when_ready() {
  tries=1
  while [ "$tries" -le 3 ]; do
    dump_screen
    point=$(find_control "$@")
    if [ -n "$point" ]; then
      tap_at "$point"
      sleep 5
      return 0
    fi
    sleep 3
    tries=$((tries + 1))
  done
  return 1
}

saf_pick_folder() {
  folder="${SAF_FOLDER:-1DMP}"
  # Called after every confirm tap, but only the screens that carry the picker need
  # work; anything else would spend three retries per label finding nothing.
  dump_screen
  case "$dump" in
    *"USE THIS FOLDER"*|*"CREATE NEW FOLDER"*) ;;
    *) return 0 ;;
  esac
  attempt=1
  # The app names the folder it wants once it has been refused: "access to
  # /Download/1DMP is required" (run 52861992864). Read that name and grant again
  # rather than hardcoding a vendor path.
  while [ "$attempt" -le 2 ]; do
    # The button is the goal, and the picker usually opens already inside the folder -
    # its name then only shows in the breadcrumb, so tapping a "folder row" moves
    # nothing (run 52905816453 tapped the breadcrumb and stayed on the same screen).
    if ! tap_when_ready "+use this folder"; then
      state=$(printf '%s' "$dump" | python3 "$ROOT/.github/scripts/ui-confirm.py" \
        --state "use this folder" 2>/dev/null || true)
      case "$state" in
        live)
          echo "--- USE THIS FOLDER is live but reports no bounds, tapping the bottom bar ---"
          tap_bottom_bar || true
          ;;
        *)
          existing=$(find_control "=$folder")
          if [ -n "$existing" ]; then
            echo "--- Download/$folder is already listed, entering it ---"
            printf '%s' "$dump" | grep -oE "<node[^>]*(text|content-desc)=\"$folder\"[^>]*>" | head -5 || true
          else
            case "$dump" in
              *"CREATE NEW FOLDER"*)
                if tap_when_ready "=create new folder"; then
                  dump_screen
                  field=$(find_control "=folder name")
                  if [ -n "$field" ]; then
                    tap_at "$field"
                    sleep 2
                  fi
                  adb shell input text "$folder" 2>&1 | tr -d '\r' || true
                  sleep 2
                  tap_when_ready "=ok" || true
                fi
                ;;
            esac
          fi
          tap_when_ready "=$folder" || true
          tap_when_ready "+use this folder" || true
          ;;
      esac
    fi
    # The picker ends with "Allow <app> to access files in <folder>?", which is the
    # grant itself: without it the download never starts (run 52860728686).
    if tap_when_ready "=allow"; then
      SAF_GRANTED=1
    fi
    dump_screen
    case "$dump" in
      *"is required"*)
        required=$(printf '%s' "$dump" | grep -oE 'access to /[^ ]+' | tail -1 | sed 's|.*/||')
        if [ -n "$required" ] && [ "$required" != "$folder" ]; then
          echo "--- the app requires Download/$required, granting that instead ---"
          folder="$required"
          tap_when_ready "=yes" || true
          attempt=$((attempt + 1))
          continue
        fi
        ;;
    esac
    break
  done
  # A picker left open hides the app from every later probe (run 52855552629 measured
  # zero events), so never leave it up.
  dump_screen
  case "$dump" in
    *"USE THIS FOLDER"*|*"CREATE NEW FOLDER"*)
      # The list row carries no label this script can match (only the breadcrumb and a
      # toolbar chip do), so fall back to the keyboard: focus, open the first row, then
      # take the button that is now live.
      echo "--- the picker is still open; what a tap could reach ---"
      printf '%s' "$dump" | python3 "$ROOT/.github/scripts/ui-confirm.py" --list | head -20 | redact || true
      echo "--- keyboard fallback: focus the list, open the first folder ---"
      adb shell input keyevent 61 2>&1 | tr -d '\r' || true
      adb shell input keyevent 20 2>&1 | tr -d '\r' || true
      adb shell input keyevent 66 2>&1 | tr -d '\r' || true
      sleep 4
      if tap_when_ready "+use this folder"; then
        if tap_when_ready "=allow"; then
          SAF_GRANTED=1
        fi
      fi
      dump_screen
      case "$dump" in
        *"USE THIS FOLDER"*|*"CREATE NEW FOLDER"*)
          echo "::warning::the folder picker is still open, backing out so the probes can run"
          adb shell input keyevent 4 2>&1 | tr -d '\r' || true
          sleep 3
          ;;
      esac
      ;;
  esac
}

# The app can open on a first-run language or permission screen, and until that is
# dismissed every probe lands behind it (run 52846628323: the only labels in the dump
# were the language picker, so no download ever started).
clear_prompts() {
  round=1
  while [ "$round" -le 3 ]; do
    dump_screen
    if [ -z "$dump" ]; then
      return 0
    fi
    case "$dump" in
      *"CREATE NEW FOLDER"*|*"USE THIS FOLDER"*)
        saf_pick_folder
        return 0
        ;;
    esac
    point=$(find_control SELECT CONTINUE NEXT SKIP ALLOW AGREE ACCEPT WAIT OK)
    if [ -z "$point" ]; then
      return 0
    fi
    echo "--- dismissing first-run prompt at $point ---"
    tap_at "$point"
    sleep 4
    round=$((round + 1))
  done
}

# The downloader opens a "new download" screen and waits for a tap; until it gets
# one nothing is fetched, so there is no Java HTTP and nothing to decrypt. Find the
# confirm control by its label and tap its centre - fixed coordinates are not
# stable across densities, and a wrong tap is worse than no tap.
confirm_dialog() {
  dismiss_anr
  echo "--- ui dump: looking for a confirm control ---"
  attempt=1
  # the dialog can lag the intent by a few seconds, so retry before giving up
  while [ "$attempt" -le 3 ]; do
    dump_screen
    if [ -n "$dump" ]; then
      point=$(find_control)
      if [ -n "$point" ]; then
        echo "--- confirming the download at $point ---"
        tap_at "$point"
        sleep 12
        saf_pick_folder
        # Whether the download started is only visible on screen: a queued row, a
        # permission prompt and a rejection each leave a different label behind.
        echo "--- screen after the tap ---"
        adb shell dumpsys window 2>/dev/null | grep -E 'mCurrentFocus' | tr -d '\r' || true
        dump_screen
        echo "--- labels after the tap (${#dump} bytes) ---"
        printf '%s' "$dump" | grep -oE '(text|content-desc)="[^"]+"' | head -25 | redact || true
        return 0
      fi
    fi
    attempt=$((attempt + 1))
    sleep 4
    dismiss_anr
  done
  echo "::warning::no confirm control in the ui dump, download not started"
  # Without this the next reader cannot tell "no dump" from "wrong screen", and the
  # control names are the only way to pick the right one.
  echo "--- focused window ---"
  adb shell dumpsys window 2>/dev/null | grep -E 'mCurrentFocus' | tr -d '\r' || true
  echo "--- dump size and labels (${#dump} bytes) ---"
  printf '%s' "$dump" | grep -oE '(text|content-desc)="[^"]+"' | head -20 | redact || true
}

PROBE_CRASH=0
CRASH_OFFSET=0

# The app refuses the root of Download and names the folder it wants (run 52861992864:
# "access to /storage/emulated/0/Download/1DMP is required"). Creating it up front means
# the picker already lists it, so the flow only has to enter an existing row instead of
# creating a folder - the create step is the part that kept failing.
adb shell mkdir -p "/sdcard/Download/$SAF_FOLDER" 2>&1 | tr -d '\r' || true
# DocumentsUI only lists a folder it has indexed.
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE \
  -d "file:///sdcard/Download/$SAF_FOLDER" >/dev/null 2>&1 || true

adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 || true
sleep 6
clear_prompts
echo "--- processes for $PKG (more than one means the browser may be elsewhere) ---"
adb shell ps -A 2>/dev/null | grep -F "$PKG" | tr -d '\r' || true
echo "--- foreground after launch ---"
adb shell dumpsys window 2>/dev/null | grep -E 'mCurrentFocus' | tr -d '\r' || true
probe page "https://example.com/"
if [ -n "$DOWNLOAD_ACT" ]; then
  # The app's own downloader fetches over Java HTTP, the only traffic the TLS tap
  # can decrypt. A URI shape it does not expect can kill it, so the probe is
  # fenced: a death here is reported and kept out of the crash verdict below.
  echo "--- probe downloader: $PROBE_URL -> $DOWNLOAD_ACT ---"
  CRASH_OFFSET=$(wc -l < frida.log)
  adb shell am start -n "$PKG/$DOWNLOAD_ACT" -a android.intent.action.VIEW \
    -d "$PROBE_URL" -t application/octet-stream 2>&1 | tr -d '\r' || true
  sleep 12
  if app_alive; then
    confirm_dialog
  fi
  if [ "$SAF_GRANTED" -eq 1 ] && app_alive; then
    echo "--- destination granted, asking for the download again ---"
    adb shell am start -n "$PKG/$DOWNLOAD_ACT" -a android.intent.action.VIEW \
      -d "$PROBE_URL" -t application/octet-stream 2>&1 | tr -d '\r' || true
    sleep 10
    confirm_dialog
  fi
  if app_alive; then
    CRASH_OFFSET=0
  else
    echo "::warning::$PKG died on the download probe; that crash is excluded from the verdict"
    PROBE_CRASH=1
  fi
else
  # An explicit MIME type keeps the renderer from claiming the URL, so the request
  # goes through the app's downloader instead of its WebView.
  probe download "$PROBE_URL" application/octet-stream
  if app_alive; then
    confirm_dialog
  fi
fi
if [ "$PROBE_CRASH" -eq 0 ]; then
  echo "--- sharing the download link (apps that take links through SEND) ---"
  adb shell am start -a android.intent.action.SEND -t text/plain \
    --es android.intent.extra.TEXT "$PROBE_URL" 2>&1 | tr -d '\r' || true
  sleep 8
  if [ -n "$SETTINGS_ACT" ]; then
    echo "--- opening $SETTINGS_ACT (filter lists and update checks fetch from Java) ---"
    adb shell am start -n "$PKG/$SETTINGS_ACT" 2>&1 | tr -d '\r' || true
    sleep 10
  fi
  echo "--- foreground window ---"
  adb shell dumpsys window 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp' | tr -d '\r' || true
  adb shell input swipe 540 1600 540 600 200 || true
  adb shell input swipe 540 1600 540 600 200 || true
  sleep 10
else
  echo "--- remaining probes skipped: the app is gone ---"
fi
kill "$FPID" 2>/dev/null || true
wait "$FPID" 2>/dev/null || true
stop_proxy

echo "=== frida log (head) ==="
head -200 frida.log | redact || true
echo "=== hooks and traffic ==="
grep -E '^\[(\*|!|okhttp|http|sock|webview|tls-in|tls-out)\]' frida.log | head -200 | redact || true
if ! grep -q "hook loaded" frida.log; then
  echo "::error::Frida did not load hook.js into $PKG"
  exit 1
fi
if grep -qiE "frida: error:|failed to (spawn|connect|attach)|unable to connect" frida.log; then
  echo "::error::Frida could not attach to $PKG"
  exit 1
fi

CRASHED=0
if [ "$CRASH_OFFSET" -gt 0 ]; then
  CRASH_LOG=$(awk -v n="$CRASH_OFFSET" 'NR > n' frida.log)
else
  CRASH_LOG=$(cat frida.log)
fi
if printf '%s\n' "$CRASH_LOG" | grep -q 'Process crashed'; then
  echo "::error::$PKG crashed while instrumented; dynamic results are not trustworthy"
  printf '%s\n' "$CRASH_LOG" | grep -A3 'Abort message' | head -5 || true
  CRASHED=1
fi

echo "=== processes instrumented ==="
grep -E '^\[\*\] hooks loaded into ' frida.log | sed 's/^/  /' || true
# a child process is labelled "<pkg>:<name> (pid N)"; the main one has no colon
CHILD_PROCS=$(grep -cE '^\[\*\] hooks loaded into [^:]+:[^:]+ \(pid ' frida.log || true)
echo "child processes instrumented: ${CHILD_PROCS:-0}"
if [ "${CHILD_PROCS:-0}" -eq 0 ] \
  && grep -q 'android:process=' "$ROOT/out/static/apktool_src/AndroidManifest.xml" 2>/dev/null; then
  echo "::warning::the manifest declares android:process components but none was instrumented; their traffic is unhooked"
fi

echo "=== events per tap ==="
for tap in http sock webview tls-in tls-out; do
  printf '  %-8s %s\n' "$tap" "$(grep -cE "^\[$tap\]" frida.log || true)"
done

NET_EVENTS=$(grep -cE '^\[(http|sock|webview|tls-in|tls-out)\]' frida.log || true)
PROXY_FLOWS=$(grep -cE ' -> ' "$MITM_LOG" 2>/dev/null || true)
echo "network events captured: ${NET_EVENTS:-0} (taps), ${PROXY_FLOWS:-0} (proxy)"
if [ "${NET_EVENTS:-0}" -eq 0 ] && [ "${PROXY_FLOWS:-0}" -eq 0 ] && [ "$CRASHED" -eq 0 ]; then
  echo "::warning::neither the taps nor the proxy saw any traffic; check hook.js and the proxy setup against $PKG"
fi
# A tap that installs and then sees nothing means the traffic left through a path it
# does not cover: a process the hooks were never loaded into, or a native stack. The
# proxy is the backstop, so this is only a gap when it saw nothing either.
if grep -qE 'conscrypt tls tap installed|native tls tap installed|conscrypt native tap installed' frida.log \
  && ! grep -qE '^\[tls-(in|out)\]' frida.log \
  && [ "${PROXY_FLOWS:-0}" -eq 0 ]; then
  echo "::warning::TLS tap installed but no plaintext and no proxied flow: the transfer ran outside every tap"
fi
if [ "$CRASHED" -eq 1 ]; then
  exit 1
fi
