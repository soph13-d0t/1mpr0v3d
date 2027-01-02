#!/usr/bin/env bash
# UI feature tests for dmr.apk on a booted emulator.
#
# Runs inside reactivecircus/android-emulator-runner, which executes the `script`
# input line by line in separate shells - hence the single `bash ui-test.sh` call
# and this file holding the actual flow.
#
# Every test leaves a screenshot and a uiautomator dump under out/ui so a failure
# can be read without a rerun; the run ends with report.md and junit.xml, and the
# job fails if any test failed.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT" || exit 1

APK="$ROOT/dmr.apk"
OUT="$ROOT/out/ui"
SHOTS="$OUT/screens"
DUMPS="$OUT/dumps"
REPORT="$OUT/report.md"
JUNIT="$OUT/junit.xml"
MANIFEST="$OUT/decoded/AndroidManifest.xml"
CONFIRM="$ROOT/.github/scripts/ui-confirm.py"
TARGETS="$ROOT/.github/scripts/ui-targets.py"

PKG="${PKG:-}"
SAF_FOLDER="${SAF_FOLDER:-1DMP}"
APKTOOL_JAR="${APKTOOL_JAR:-/tmp/apktool.jar}"

LAUNCHER_ACT=""
DEEPLINK_ACT=""
SETTINGS_ACT=""
DOWNLOAD_ACT=""

# Every prompt that stands between the launcher and the download list, in the
# wording the app uses. YES is the app's own storage-grant answer; leaving it out
# is what let the grant dialog be scored as the main screen and as the downloader.
PROMPT_CONTROLS=(SELECT CONTINUE NEXT SKIP ALLOW AGREE ACCEPT WAIT OK YES)
# The app asks for the Download/<folder> grant in its own dialog before it ever
# opens SAF, so this text - not the absence of a picker - is what proves the
# request was made.
GRANT_PROMPT="Do you want to grant access?"

DUMP=""
DETAIL=""
SKIP_REASON=""
BLOCKED=0
SAF_GRANTED=0
SAF_GRANTED_FOLDER=""
SAF_WRONG_FOLDER=""
SAF_ROW_TECHNIQUE=tap
FINALIZED=0
TEST_STARTED=0
RESULT_NAMES=()
RESULT_STATUS=()
RESULT_DETAIL=()
RESULT_MS=()

# --------------------------------------------------------------------------- results

record() {
  RESULT_NAMES+=("$1")
  RESULT_STATUS+=("$2")
  RESULT_DETAIL+=("${3:-}")
  RESULT_MS+=("$(test_ms)")
  TEST_STARTED=0
}

now_ms() {
  date +%s%3N
}

test_ms() {
  if [ "$TEST_STARTED" -eq 0 ]; then
    echo 0
  else
    echo $(( $(now_ms) - TEST_STARTED ))
  fi
}

fmt_s() {
  printf '%d.%03d' "$(( $1 / 1000 ))" "$(( $1 % 1000 ))"
}

count_status() {
  local want="$1" n=0 status
  for status in ${RESULT_STATUS[@]+"${RESULT_STATUS[@]}"}; do
    [ "$status" = "$want" ] && n=$((n + 1))
  done
  echo "$n"
}

xml_escape() {
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' <<<"$1"
}

write_junit() {
  local i total=0
  for i in ${RESULT_MS[@]+"${!RESULT_MS[@]}"}; do
    total=$((total + ${RESULT_MS[$i]}))
  done
  {
    printf '<?xml version="1.0" encoding="UTF-8"?>\n'
    printf '<testsuite name="ui-test" tests="%d" failures="%d" skipped="%d" time="%s">\n' \
      "${#RESULT_NAMES[@]}" "$(count_status FAIL)" "$(count_status SKIP)" "$(fmt_s "$total")"
    for i in "${!RESULT_NAMES[@]}"; do
      case "${RESULT_STATUS[$i]}" in
        PASS) printf '  <testcase name="%s" time="%s"/>\n' \
                "$(xml_escape "${RESULT_NAMES[$i]}")" "$(fmt_s "${RESULT_MS[$i]}")" ;;
        SKIP) printf '  <testcase name="%s" time="%s"><skipped message="%s"/></testcase>\n' \
                "$(xml_escape "${RESULT_NAMES[$i]}")" "$(fmt_s "${RESULT_MS[$i]}")" \
                "$(xml_escape "${RESULT_DETAIL[$i]}")" ;;
        *)    printf '  <testcase name="%s" time="%s"><failure message="%s"/></testcase>\n' \
                "$(xml_escape "${RESULT_NAMES[$i]}")" "$(fmt_s "${RESULT_MS[$i]}")" \
                "$(xml_escape "${RESULT_DETAIL[$i]}")" ;;
      esac
    done
    printf '</testsuite>\n'
  } >"$JUNIT"
}

write_report() {
  local i total fails skips
  total=${#RESULT_NAMES[@]}
  fails=$(count_status FAIL)
  skips=$(count_status SKIP)
  {
    printf '# UI test report\n\n'
    printf '%s of %s tests passed, %s failed, %s skipped.\n\n' \
      "$((total - fails - skips))" "$total" "$fails" "$skips"
    printf '| # | Test | Result | Time | Detail |\n|---|---|---|---|---|\n'
    for i in "${!RESULT_NAMES[@]}"; do
      printf '| %s | %s | %s | %ss | %s |\n' "$((i + 1))" "${RESULT_NAMES[$i]}" \
        "${RESULT_STATUS[$i]}" "$(fmt_s "${RESULT_MS[$i]}")" "${RESULT_DETAIL[$i]//|/\\|}"
    done
    printf '\nTargets: package=%s launcher=%s deeplink=%s settings=%s download=%s\n' \
      "${PKG:-unknown}" "${LAUNCHER_ACT:-none}" "${DEEPLINK_ACT:-none}" \
      "${SETTINGS_ACT:-none}" "${DOWNLOAD_ACT:-none}"
    printf '\nArtefacts: screens/ (png per stage), dumps/ (uiautomator xml), logcat.txt.\n'
  } >"$REPORT"
}

finalize() {
  [ "$FINALIZED" -eq 1 ] && return 0
  FINALIZED=1
  mkdir -p "$OUT"
  write_junit
  write_report
  cat "$REPORT"
}

trap finalize EXIT

skip() {
  SKIP_REASON="$1"
  echo "  skip: $1"
}

# --------------------------------------------------------------------------- ui primitives

dump_ui() {
  local name="$1" tries=1
  rm -f "$DUMPS/$name.xml"
  while [ "$tries" -le 3 ]; do
    adb shell uiautomator dump /sdcard/window_dump.xml >/dev/null 2>&1 || true
    DUMP=$(adb shell cat /sdcard/window_dump.xml 2>/dev/null | tr -d '\r' || true)
    # uiautomator refuses to dump while a window animates ("could not get idle state")
    [ -n "$DUMP" ] && break
    sleep 2
    tries=$((tries + 1))
  done
  [ -n "$DUMP" ] && printf '%s' "$DUMP" >"$DUMPS/$name.xml"
  return 0
}

find_control() {
  printf '%s' "$DUMP" | python3 "$CONFIRM" "$@" 2>/dev/null || true
}

tap_at() {
  local point="$1" out
  echo "  tap $point"
  # a point is "x y" and has to reach adb as two argv entries
  # shellcheck disable=SC2086
  out=$(adb shell input tap $point 2>&1 | tr -d '\r' || true)
  # injection can fail without a non-zero exit, and a silent no-op looks exactly
  # like a tap the app ignored
  [ -n "$out" ] && echo "    input: $out"
}

# `input tap` is a zero-length press, which some DocumentsUI builds ignore on list
# items (run 53283589347 tapped the 1DMP card 8 times at a point the screenshot
# confirms is on the card and stayed on Download). A held press injects a real
# down/move/up sequence instead.
press_at() {
  local point="$1" out
  echo "  hold $point"
  # shellcheck disable=SC2086
  out=$(adb shell input swipe $point $point 150 2>&1 | tr -d '\r' || true)
  [ -n "$out" ] && echo "    input: $out"
}

# The D-pad needs no coordinates: it moves the picker's own focus onto the first item
# and opens it. Used when neither press moves the picker.
press_dpad() {
  adb shell input keyevent 20 >/dev/null 2>&1 || true
  sleep 1
  adb shell input keyevent 23 >/dev/null 2>&1 || true
  sleep 1
}

shot() {
  adb exec-out screencap -p >"$SHOTS/$1.png" 2>/dev/null || true
}

foreground() {
  adb shell dumpsys window 2>/dev/null | tr -d '\r' |
    sed -n 's/.*mCurrentFocus=//p' | head -1
}

app_alive() {
  [ -n "$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r')" ]
}

app_foreground() {
  case "$(foreground)" in
    *"$PKG/"*) return 0 ;;
  esac
  return 1
}

# A control can lag the screen it belongs to, so retry before declaring it absent.
tap_when_ready() {
  local tries=1 point
  while [ "$tries" -le 3 ]; do
    dump_ui "tap-when-ready-$tries"
    point=$(find_control "$@")
    if [ -n "$point" ]; then
      tap_at "$point"
      sleep 4
      return 0
    fi
    sleep 3
    tries=$((tries + 1))
  done
  return 1
}

start_activity() {
  local act="$1"
  shift
  adb shell am start -W -n "$PKG/$act" "$@" 2>&1 | tr -d '\r' || true
}

unreachable() {
  grep -qE 'SecurityException|Permission Denial|Error type 3|does not exist' <<<"$1"
}

# "Activity not started, its current task has been brought to the front" means am
# never created the screen: whatever the dump shows next belongs to the task that
# was already there. Run 53151986744 read that dialog back as the downloader.
not_started() {
  grep -qE 'Activity not started' <<<"$1"
}

# The app's own scoped-storage dialog sits above the download list until YES is
# tapped, so every probe after it answers with the dialog instead of the app.
grant_prompt_up() {
  grep -qF "$GRANT_PROMPT" <<<"$DUMP"
}

folder_picker_up() {
  case "$DUMP" in
    *"USE THIS FOLDER"*|*"CREATE NEW FOLDER"*) return 0 ;;
  esac
  return 1
}

# --------------------------------------------------------------------------- discovery

discover_package() {
  if [ -n "$PKG" ]; then
    return 0
  fi
  PKG=$(aapt dump badging "$APK" 2>/dev/null |
    sed -n "s/.*package: name='\([^']*\)'.*/\1/p" | head -1)
  [ -n "$PKG" ] || PKG=$(aapt2 dump badging "$APK" 2>/dev/null |
    sed -n "s/.*package: name='\([^']*\)'.*/\1/p" | head -1)
}

discover_targets() {
  mkdir -p "$OUT"
  if ! java -jar "$APKTOOL_JAR" d -f -s "$APK" -o "$OUT/decoded" >"$OUT/apktool.log" 2>&1; then
    echo "::warning::apktool could not decode the manifest, see out/ui/apktool.log"
    return 0
  fi
  [ -f "$MANIFEST" ] || return 0
  local targets
  targets=$(python3 "$TARGETS" "$MANIFEST" "$PKG" 2>/dev/null || true)
  LAUNCHER_ACT=$(sed -n 's/^launcher=//p' <<<"$targets")
  DEEPLINK_ACT=$(sed -n 's/^deeplink=//p' <<<"$targets")
  SETTINGS_ACT=$(sed -n 's/^settings=//p' <<<"$targets")
  DOWNLOAD_ACT=$(sed -n 's/^download=//p' <<<"$targets")
}

# --------------------------------------------------------------------------- tests

test_install() {
  adb install -r "$APK" >"$OUT/install.log" 2>&1 || true
  # A slow emulator registers the package a moment after adb reports success.
  local tries=1
  while [ "$tries" -le 5 ]; do
    if adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx "package:$PKG"; then
      DETAIL="installed $PKG"
      return 0
    fi
    sleep 2
    tries=$((tries + 1))
  done
  DETAIL="$PKG is not installed, see out/ui/install.log"
  return 1
}

test_launch() {
  local out=""
  if [ -n "$LAUNCHER_ACT" ]; then
    out=$(start_activity "$LAUNCHER_ACT")
  fi
  # A name read from the manifest can still be unusable - a disabled alias is not
  # installed - and the launcher intent is the same entry a user takes.
  if [ -z "$out" ] || unreachable "$out" || not_started "$out"; then
    echo "  ${LAUNCHER_ACT:-$PKG} is not startable from the shell, using the launcher intent"
    out="$out$(adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 2>&1 | tr -d '\r' || true)"
  fi
  printf '%s\n' "$out" >"$OUT/launch.log"

  local tries=1
  while [ "$tries" -le 10 ]; do
    app_alive && app_foreground && break
    sleep 2
    tries=$((tries + 1))
  done
  dump_ui launch
  shot launch

  if ! app_alive; then
    DETAIL="the process died during launch, see out/ui/launch.log"
    return 1
  fi
  if ! app_foreground; then
    DETAIL="foreground is $(foreground)"
    return 1
  fi
  DETAIL="launched ${LAUNCHER_ACT:-$PKG}"
}

# A language picker, a permission prompt or the storage-grant dialog on first run
# sits above everything, so until it is dismissed no later test can see the app.
test_first_run() {
  local round=1 point
  while [ "$round" -le 5 ]; do
    dump_ui "first-run-$round"
    if folder_picker_up; then
      DETAIL="the folder picker is up, left to the storage test"
      return 0
    fi
    point=$(find_control "${PROMPT_CONTROLS[@]}")
    [ -n "$point" ] || break
    tap_at "$point"
    sleep 4
    round=$((round + 1))
  done
  shot first-run
  dump_ui first-run-final
  point=$(find_control "${PROMPT_CONTROLS[@]}")
  if [ -n "$point" ]; then
    DETAIL="a first-run prompt is still up after 5 rounds"
    return 1
  fi
  DETAIL="dismissed $((round - 1)) prompt(s)"
}

test_main_screen() {
  dump_ui main
  shot main
  if [ -z "$DUMP" ]; then
    DETAIL="uiautomator returned no dump"
    return 1
  fi
  # The grant dialog carries labels of its own, so a node count alone cannot tell
  # the download list from the dialog covering it.
  if grant_prompt_up; then
    DETAIL="the storage grant dialog is up, the download list is not reachable"
    return 1
  fi
  if folder_picker_up; then
    DETAIL="the folder picker is up, the download list is not reachable"
    return 1
  fi
  local labels
  labels=$(printf '%s' "$DUMP" | grep -oE '(text|content-desc)="[^"]+"' | wc -l)
  if [ "$labels" -lt 3 ]; then
    DETAIL="only $labels labelled nodes on screen"
    return 1
  fi
  if ! app_foreground; then
    DETAIL="foreground is $(foreground)"
    return 1
  fi
  DETAIL="$labels labelled nodes"
}

# The app demands Download/<folder> and opens SAF, whose root is refused; until
# the grant lands every later probe is answered by the picker instead of the app.

# SAF opens on Download, which it will not grant ("Can't use this folder"), and
# leaves USE THIS FOLDER disabled until the folder itself is entered. The row is not
# clickable in the dump - DocumentsUI handles taps in the RecyclerView - so the row's
# bounds are tapped, twice, because the first tap only focuses the list.
#
# The folder is deliberately not pre-created here any more. Run 53280476345 did that
# with `mkdir`, the picker then listed a folder the harness could not open, and
# "create new folder" answered "1DMP (1)" - a grant the app rejects. When the row is
# missing the caller creates the folder from inside the picker instead, which also
# enters it.
saf_tap_row() {
  local point
  point=$(printf '%s' "$DUMP" | python3 "$CONFIRM" --row "$SAF_FOLDER" 2>/dev/null || true)
  [ -n "$point" ] || return 1
  case "$SAF_ROW_TECHNIQUE" in
    hold) press_at "$point" ;;
    dpad) press_dpad ;;
    *) tap_at "$point"; sleep 1; tap_at "$point" ;;
  esac
  sleep 3
}

# The folder the picker is showing, as DocumentsUI labels it.
saf_current_folder() {
  printf '%s' "$DUMP" | python3 "$CONFIRM" --folder 2>/dev/null || true
}

# The folder the SAF allow dialog is about to grant.
saf_allow_folder() {
  printf '%s' "$DUMP" | python3 "$CONFIRM" --access-folder 2>/dev/null || true
}

# The app's own objection, "granted X but Y is required": the grant missed.
saf_regrant_prompt_up() {
  printf '%s' "$DUMP" | grep -qiF "Do you want to grant access again"
}

saf_regrant_mismatch() {
  printf '%s' "$DUMP" | python3 "$CONFIRM" --access-mismatch 2>/dev/null || true
}

# A duplicate the picker created next to the real folder is ours to clean up, so the
# next attempt starts from the state the app expects instead of "1DMP (1)" forever.
saf_drop_duplicate() {
  local name="$1"
  case "$name" in
    "$SAF_FOLDER ("*")") adb shell rm -rf "/sdcard/Download/$name" >/dev/null 2>&1 || true ;;
  esac
}

# Leave a folder the app did not ask for, so the row for the real one is reachable.
saf_leave_folder() {
  adb shell input keyevent 4 >/dev/null 2>&1 || true
  sleep 2
  dump_ui "saf-back"
}

# Creating the folder from inside the picker also enters it, which reaches an enabled
# USE THIS FOLDER without touching a list row at all. It is only a fallback: when the
# row is already listed, creating the same name again produces "<name> (1)".
saf_create_folder() {
  local point
  if [ -n "$(printf '%s' "$DUMP" | python3 "$CONFIRM" --row "$SAF_FOLDER" 2>/dev/null || true)" ]; then
    echo "  skip: $SAF_FOLDER is already listed, tapping the row instead of creating it"
    return 1
  fi
  point=$(find_control "+create new folder")
  [ -n "$point" ] || return 1
  tap_at "$point"
  sleep 3
  adb shell input text "$SAF_FOLDER" >/dev/null 2>&1 || true
  sleep 2
  dump_ui "saf-new-folder"
  point=$(find_control "=create" "=ok" "=save" "=done")
  [ -n "$point" ] || return 1
  tap_at "$point"
  sleep 4
  dump_ui "saf-created"
  local created
  created=$(saf_current_folder)
  if [ -n "$created" ] && [ "$created" != "$SAF_FOLDER" ]; then
    echo "  warning: the picker created $created, not $SAF_FOLDER"
    saf_drop_duplicate "$created"
  fi
}

saf_state() {
  printf '%s' "$DUMP" | python3 "$CONFIRM" --state "use this folder" 2>/dev/null || true
}

# Inside the folder DocumentsUI reports the button as enabled with bounds [0,0][0,0],
# so the dump holds no coordinate for it, and its window bounds stop short of the bar:
# on the API 30 image the button covers y 2092..2191 of a 2340px display (measured on
# the run 53165682013 screenshot), i.e. 91.5% down. Each offset is confirmed by the
# allow dialog it has to raise.
#
# The allow dialog names the folder it is about to grant, and that name - not the fact
# that a tap happened - is what the caller checks: run 53280476345 granted
# Download/1DMP (1) and reported it as Download/1DMP.
saf_press_use_folder() {
  local point size height offset
  point=$(find_control "+use this folder")
  if [ -n "$point" ]; then
    tap_at "$point"
    sleep 4
    dump_ui "saf-allow"
    point=$(find_control "=allow")
    if [ -n "$point" ]; then
      SAF_GRANTED_FOLDER=$(saf_allow_folder)
      tap_at "$point"
      sleep 4
      SAF_GRANTED=1
    fi
    return 0
  fi
  size=$(adb shell wm size 2>/dev/null | tr -d '\r' |
    sed -n 's/.*: \([0-9]*\)x\([0-9]*\).*/\1 \2/p' | head -1 || true)
  [ -n "$size" ] || return 1
  height=${size##* }
  for offset in 915 905 925; do
    tap_at "$(( ${size%% *} / 2 )) $((height * offset / 1000))"
    sleep 3
    dump_ui "saf-use-$offset"
    point=$(find_control "=allow")
    if [ -n "$point" ]; then
      SAF_GRANTED_FOLDER=$(saf_allow_folder)
      tap_at "$point"
      sleep 4
      SAF_GRANTED=1
      return 0
    fi
  done
  return 1
}

saf_pick_folder() {
  local attempt=1 state folder
  while [ "$attempt" -le 6 ]; do
    dump_ui "saf-$attempt"
    state=$(saf_state)
    folder=$(saf_current_folder)
    if [ "$state" = "live" ]; then
      # Never grant a duplicate the picker created for itself: "1DMP (1)" is what
      # "create new folder" answers when 1DMP is already there, and the app replies
      # to that grant with err_access_to_x_was_granted_need_y_access (run 53280476345).
      if saf_is_duplicate "$folder"; then
        SAF_WRONG_FOLDER="$folder"
        echo "  skip: the picker is inside $folder, not $SAF_FOLDER"
        saf_leave_folder
      else
        saf_press_use_folder && return 0
      fi
    else
      # Escalate how the folder is entered before creating it: a tap, then a held
      # press, then the D-pad, then a create from inside the picker (which is the only
      # way in when the folder is not listed at all).
      case "$attempt" in
        2) SAF_ROW_TECHNIQUE=hold ;;
        3) SAF_ROW_TECHNIQUE=dpad ;;
        *) SAF_ROW_TECHNIQUE=tap ;;
      esac
      if [ "$attempt" = 4 ]; then
        saf_create_folder || saf_tap_row || true
      else
        saf_tap_row || saf_create_folder || true
      fi
    fi
    attempt=$((attempt + 1))
  done
  return 0
}

# DocumentsUI makes "<name> (1)" when "<name>" is taken; that folder is never the
# one the app asks for.
saf_is_duplicate() {
  case "$1" in
    "$SAF_FOLDER ("*")") return 0 ;;
  esac
  return 1
}

test_storage_grant() {
  SAF_GRANTED=0
  SAF_GRANTED_FOLDER=""
  dump_ui storage-before
  # The app answers a grant for any other folder with its own "granted X but Y is
  # required" dialog, so an objection on screen means storage is not granted however
  # the picker got here.
  if saf_regrant_prompt_up; then
    DETAIL="the app rejected the grant and asked again ($(saf_regrant_mismatch))"
    return 1
  fi
  # The app asks in its own dialog first and only opens SAF once YES is tapped, so
  # the request starts here - a missing picker on its own means the question was
  # never answered, not that storage was already granted.
  if grant_prompt_up; then
    local point
    point=$(find_control yes)
    if [ -z "$point" ]; then
      DETAIL="the grant dialog is up with no tappable YES"
      return 1
    fi
    tap_at "$point"
    sleep 5
    dump_ui storage-after
    shot storage-after
    if grant_prompt_up; then
      DETAIL="the grant dialog survived the YES tap"
      return 1
    fi
    if saf_regrant_prompt_up; then
      DETAIL="the app rejected the grant and asked again ($(saf_regrant_mismatch))"
      return 1
    fi
  fi
  if ! folder_picker_up; then
    DETAIL="no grant dialog and no folder picker: storage already granted"
    return 0
  fi
  SAF_WRONG_FOLDER=""
  saf_pick_folder
  dump_ui storage-after
  shot storage-after
  if folder_picker_up; then
    DETAIL="the folder picker is still open"
    return 1
  fi
  if saf_regrant_prompt_up; then
    DETAIL="the app rejected the grant and asked again ($(saf_regrant_mismatch))"
    return 1
  fi
  if [ "$SAF_GRANTED" -ne 1 ]; then
    DETAIL="the picker closed without an allow tap"
    return 1
  fi
  if [ -n "$SAF_GRANTED_FOLDER" ] && [ "$SAF_GRANTED_FOLDER" != "$SAF_FOLDER" ]; then
    DETAIL="granted Download/$SAF_GRANTED_FOLDER, the app asked for Download/$SAF_FOLDER"
    return 1
  fi
  if [ -n "$SAF_WRONG_FOLDER" ]; then
    DETAIL="granted Download/${SAF_GRANTED_FOLDER:-$SAF_FOLDER} after the picker opened on $SAF_WRONG_FOLDER"
    return 1
  fi
  DETAIL="granted Download/${SAF_GRANTED_FOLDER:-$SAF_FOLDER}"
}

test_deeplink() {
  local before="$DUMP" out
  local args=(-a android.intent.action.VIEW -d "https://example.com/")
  if [ -n "$DEEPLINK_ACT" ]; then
    out=$(start_activity "$DEEPLINK_ACT" "${args[@]}")
  else
    out=$(adb shell am start "${args[@]}" 2>&1 | tr -d '\r' || true)
  fi
  printf '%s\n' "$out" >"$OUT/deeplink.log"
  sleep 8
  dump_ui deeplink
  shot deeplink

  if ! app_alive; then
    DETAIL="the process died on the deep link, see out/ui/deeplink.log"
    return 1
  fi
  if ! app_foreground; then
    DETAIL="foreground is $(foreground)"
    return 1
  fi
  if [ "$DUMP" = "$before" ]; then
    DETAIL="the screen did not change after the link"
    return 1
  fi
  DETAIL="loaded https://example.com/ in ${DEEPLINK_ACT:-the app}"
}

test_back_navigation() {
  local before="$DUMP"
  adb shell input keyevent 4 >/dev/null 2>&1 || true
  sleep 3
  dump_ui back
  shot back

  if ! app_alive; then
    skip "back left the app from its top screen"
    return 0
  fi
  if [ "$DUMP" = "$before" ]; then
    DETAIL="the screen did not change after back"
    return 1
  fi
  DETAIL="returned to $(foreground)"
}

# Settings and the downloader are often not exported, in which case am cannot
# start them at all - that is a reachability limit of the harness, not a bug.
run_screen_test() {
  local label="$1" act="$2" out before="$DUMP"
  shift 2
  if [ -z "$act" ]; then
    skip "the manifest has no $label activity"
    return 0
  fi
  out=$(start_activity "$act" "$@")
  printf '%s\n' "$out" >"$OUT/$label.log"
  if unreachable "$out"; then
    skip "$act cannot be started from the shell, see out/ui/$label.log"
    return 0
  fi
  # am answered "brought to the front" rather than starting the screen, so the dump
  # below describes the task that was already on top, not this activity.
  if not_started "$out"; then
    skip "$act was not started, am raised the existing task instead"
    return 0
  fi
  sleep 5
  dump_ui "$label"
  shot "$label"
  if ! app_foreground; then
    DETAIL="foreground is $(foreground)"
    return 1
  fi
  if [ -z "$DUMP" ]; then
    DETAIL="$act opened but drew no readable nodes"
    return 1
  fi
  if grant_prompt_up || folder_picker_up; then
    DETAIL="$act did not render, the storage prompt is still on top"
    return 1
  fi
  if [ -n "$before" ] && [ "$DUMP" = "$before" ]; then
    DETAIL="the screen did not change after $act"
    return 1
  fi
  DETAIL="$act rendered"
}

test_settings() {
  run_screen_test settings "$SETTINGS_ACT"
}

test_downloader() {
  run_screen_test downloader "$DOWNLOAD_ACT" \
    -a android.intent.action.VIEW -d "https://example.com/" -t application/octet-stream
}

test_no_crash() {
  adb logcat -d -v brief >"$OUT/logcat.txt" 2>/dev/null || true
  if [ ! -s "$OUT/logcat.txt" ]; then
    skip "logcat produced nothing"
    return 0
  fi
  local crashes
  # The package names the process, so it - not the header alone - decides whether a
  # block belongs to this app; other processes crash on an emulator too.
  crashes=$(grep -A3 'FATAL EXCEPTION' "$OUT/logcat.txt" | grep -F -B1 -A2 "$PKG" | head -4 || true)
  crashes="$crashes$(grep -F "ANR in $PKG" "$OUT/logcat.txt" | head -3 || true)"
  if [ -n "$crashes" ]; then
    printf '%s\n' "$crashes" >"$OUT/crash.txt"
    DETAIL="crash or ANR in $PKG, see out/ui/crash.txt"
    return 1
  fi
  DETAIL="no fatal exception or ANR"
}

# --------------------------------------------------------------------------- runner

# storage_grant runs straight after first_run: first_run hands the folder picker
# to it, and main_screen can only see the download list once the grant has landed.
TESTS=(install launch first_run storage_grant main_screen deeplink back_navigation settings downloader no_crash)
BLOCKING=(install launch)

is_blocking() {
  local want="$1" name
  for name in "${BLOCKING[@]}"; do
    [ "$name" = "$want" ] && return 0
  done
  return 1
}

run_test() {
  local name="$1"
  DETAIL=""
  SKIP_REASON=""
  echo ""
  echo "=== $name"
  TEST_STARTED=$(now_ms)

  if [ "$BLOCKED" -eq 1 ]; then
    record "$name" SKIP "blocked by an earlier failure"
    echo "--- SKIP (blocked)"
    return 0
  fi
  if "test_$name"; then
    if [ -n "$SKIP_REASON" ]; then
      record "$name" SKIP "$SKIP_REASON"
      echo "--- SKIP: $SKIP_REASON"
    else
      record "$name" PASS "$DETAIL"
      echo "--- PASS: $DETAIL"
    fi
    return 0
  fi
  record "$name" FAIL "$DETAIL"
  echo "--- FAIL: $DETAIL"
  if is_blocking "$name"; then
    BLOCKED=1
    echo "--- remaining tests are skipped"
  fi
}

main() {
  mkdir -p "$SHOTS" "$DUMPS"
  if [ ! -f "$APK" ]; then
    echo "::error::dmr.apk is missing (LFS pointer not pulled?)"
    record "apk" FAIL "dmr.apk is missing"
    exit 1
  fi

  timeout 180 adb wait-for-device || true
  discover_package
  if [ -z "$PKG" ]; then
    echo "::error::could not read a package name from dmr.apk"
    record "package" FAIL "no package name in dmr.apk"
    exit 1
  fi
  discover_targets
  echo "package: $PKG"
  echo "targets: launcher=${LAUNCHER_ACT:-none} deeplink=${DEEPLINK_ACT:-none} settings=${SETTINGS_ACT:-none} download=${DOWNLOAD_ACT:-none}"

  local name
  for name in "${TESTS[@]}"; do
    run_test "$name"
  done

  if [ "$(count_status FAIL)" -gt 0 ]; then
    exit 1
  fi
}

# ui-test.test.sh sources this file to drive the tests against recorded dumps.
if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  main "$@"
fi
