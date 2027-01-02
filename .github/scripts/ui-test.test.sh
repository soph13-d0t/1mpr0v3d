#!/usr/bin/env bash
# Replays the uiautomator dumps from run 53151986744 against the harness.
#
# That run reported 10/10 passed while the app sat on its own storage dialog for
# four stages: the dialog was scored as the main screen, as "storage already
# granted" and as the downloader. Each of those is a case below.
#
# Run: bash .github/scripts/ui-test.test.sh
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CONFIRM="$HERE/ui-confirm.py"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=/dev/null
. "$HERE/ui-test.sh"
trap - EXIT

PKG=com.turbr00t.dmr3
OUT="$TMP/out"
SHOTS="$OUT/screens"
DUMPS="$OUT/dumps"
REPORT="$OUT/report.md"
JUNIT="$OUT/junit.xml"
mkdir -p "$SHOTS" "$DUMPS"

PASSES=0
FAILS=0
ok() { PASSES=$((PASSES + 1)); echo "ok   - $1"; }
bad() { FAILS=$((FAILS + 1)); echo "FAIL - $1"; }
check_rc() { if [ "$2" -eq "$3" ]; then ok "$1"; else bad "$1 (wanted exit $2, got $3)"; fi; }
check_has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (got: $2)" ;; esac; }
check_empty() { if [ -z "$2" ]; then ok "$1"; else bad "$1 (got: $2)"; fi; }

# --------------------------------------------------------------------------- fixtures

# Verbatim from dumps/main.xml of run 53151986744: the app's own scoped-storage
# dialog, which covers the download list until YES is tapped.
cat >"$TMP/grant.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[28,700][1052,1653]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,744][1008,1609]"><node index="0" text="" resource-id="android:id/content" class="android.widget.FrameLayout" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,744][1008,1609]"><node index="0" text="" resource-id="" class="android.view.ViewGroup" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,744][1008,1609]"><node index="0" text="" resource-id="com.turbr00t.dmr3:id/contentScrollView" class="android.widget.ScrollView" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,788][1008,1433]"><node index="0" text="Android has introduced Scoped storage which restricts file access to apps.&#10;&#10;3dmr needs access to /storage/emulated/0/Download/1DMP folder to continue downloading (If the folder doesn't exists please create it, the folder name is case sensitive).&#10;&#10;Do you want to grant access?" resource-id="com.turbr00t.dmr3:id/content" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,802][1008,1419]" /></node><node index="1" text="TUTORIAL" resource-id="com.turbr00t.dmr3:id/buttonDefaultNeutral" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[105,1455][353,1587]" /><node index="2" text="NO" resource-id="com.turbr00t.dmr3:id/buttonDefaultNegative" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[579,1455][777,1587]" /><node index="3" text="YES" resource-id="com.turbr00t.dmr3:id/buttonDefaultPositive" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[777,1455][975,1587]" /></node></node></node></node></hierarchy>
XML

# What the download list looks like once the dialog is answered.
cat >"$TMP/main.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.turbr00t.dmr3" content-desc="" clickable="false" enabled="true" bounds="[0,0][1080,2280]"><node text="ALL (0)" resource-id="com.turbr00t.dmr3:id/tabAll" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" clickable="true" enabled="true" bounds="[0,312][234,420]" /><node text="DOWNLOADING (0)" resource-id="com.turbr00t.dmr3:id/tabDownloading" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" clickable="true" enabled="true" bounds="[234,312][588,420]" /><node text="FINISHED (0)" resource-id="com.turbr00t.dmr3:id/tabFinished" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" clickable="true" enabled="true" bounds="[588,312][852,420]" /><node text="ERROR (0)" resource-id="com.turbr00t.dmr3:id/tabError" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" clickable="true" enabled="true" bounds="[852,312][1080,420]" /></node></hierarchy>
XML

cat >"$TMP/settings.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node text="Settings" resource-id="" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" clickable="false" enabled="true" bounds="[0,0][400,120]" /><node text="General Settings" resource-id="" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" clickable="true" enabled="true" bounds="[0,120][1080,260]" /><node text="Advanced Settings" resource-id="" class="android.widget.TextView" package="com.turbr00t.dmr3" content-desc="" clickable="true" enabled="true" bounds="[0,260][1080,400]" /></hierarchy>
XML

cat >"$TMP/picker.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node text="1DMP" resource-id="" class="android.widget.TextView" package="com.android.documentsui" content-desc="" clickable="true" enabled="true" bounds="[0,200][1080,320]" /><node text="USE THIS FOLDER" resource-id="android:id/button1" class="android.widget.Button" package="com.android.documentsui" content-desc="" clickable="true" enabled="true" bounds="[600,2100][1000,2200]" /></hierarchy>
XML

# SAF opens on Download and refuses to grant it: USE THIS FOLDER is disabled
# with empty bounds, and the 1DMP row is listed but reports clickable="false".
cat >"$TMP/download-root.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/action_bar_root" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="android:id/content" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/coordinator_layout" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/drawer_layout" class="androidx.drawerlayout.widget.DrawerLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/app_bar" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,618]"><node index="0" text="" resource-id="com.google.android.documentsui:id/collapsing_toolbar" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,618]"><node index="0" text="" resource-id="" class="android.widget.ScrollView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,618]"><node index="0" text="" resource-id="com.google.android.documentsui:id/directory_header" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,321][1080,618]"><node index="0" text="" resource-id="com.google.android.documentsui:id/horizontal_breadcrumb" class="androidx.recyclerview.widget.RecyclerView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,321][1080,453]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,321][509,453]"><node index="0" text="sdk_gphone_x86_64" resource-id="com.google.android.documentsui:id/breadcrumb_text" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,321][443,453]" /><node index="1" text="" resource-id="com.google.android.documentsui:id/breadcrumb_arrow" class="android.widget.ImageView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[443,354][509,420]" /></node><node index="1" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[509,321][748,453]"><node index="0" text="Download" resource-id="com.google.android.documentsui:id/breadcrumb_text" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[509,321][748,453]" /></node></node><node index="2" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,453][1014,618]"><node index="0" text="FILES IN DOWNLOAD" resource-id="com.google.android.documentsui:id/header_title" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,453][882,618]" /><node index="1" text="" resource-id="com.google.android.documentsui:id/sub_menu" class="androidx.appcompat.widget.LinearLayoutCompat" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[882,469][1014,601]"><node index="0" text="" resource-id="com.google.android.documentsui:id/sub_menu_list" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="List view" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[882,469][1014,601]" /></node></node></node></node><node index="1" text="" resource-id="com.google.android.documentsui:id/toolbar_background_layout" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,321]" /><node index="2" text="" resource-id="com.google.android.documentsui:id/toolbar" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[22,167][1058,299]"><node index="0" text="Download" resource-id="" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,196][311,270]" /><node index="1" text="" resource-id="" class="androidx.appcompat.widget.LinearLayoutCompat" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[662,167][1058,299]"><node index="0" text="" resource-id="com.google.android.documentsui:id/option_menu_create_dir" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="New folder" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[662,167][794,299]" /><node index="1" text="" resource-id="com.google.android.documentsui:id/option_menu_sort" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="Sort by..." checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[794,167][926,299]" /><node index="2" text="" resource-id="" class="android.widget.ImageView" package="com.google.android.documentsui" content-desc="More options" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="true" password="false" selected="false" bounds="[926,167][1058,299]" /></node></node></node></node><node index="1" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/container_search_fragment" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]" /><node index="1" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/container_directory" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/refresh_layout" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/dir_list" class="androidx.recyclerview.widget.RecyclerView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/item_root" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[55,618][1025,940]"><node index="0" text="" resource-id="" class="com.google.android.material.card.MaterialCardView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,629][1014,929]"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,629][1014,929]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,629][1014,929]"><node index="0" text="" resource-id="com.google.android.documentsui:id/message_container" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,629][1014,794]"><node index="0" text="" resource-id="com.google.android.documentsui:id/message_icon" class="android.widget.ImageView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[88,656][198,766]" /><node index="1" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[220,629][1014,765]"><node index="0" text="Can’t use this folder" resource-id="com.google.android.documentsui:id/message_title" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[220,662][613,721]" /><node index="1" text="To protect your privacy, choose another folder" resource-id="com.google.android.documentsui:id/message_subtitle" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[220,721][892,765]" /></node></node><node index="1" text="" resource-id="com.google.android.documentsui:id/action_view" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,794][1014,929]"><node index="0" text="" resource-id="" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[88,794][992,797]" /><node index="1" text="CREATE NEW FOLDER" resource-id="com.google.android.documentsui:id/action_button" class="android.widget.Button" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[198,797][686,929]" /></node></node></node></node></node><node index="1" text="" resource-id="com.google.android.documentsui:id/item_root" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[61,946][534,1091]"><node index="0" text="" resource-id="" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[64,949][531,1088]" /><node index="1" text="" resource-id="" class="com.google.android.material.card.MaterialCardView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[67,952][528,1085]"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[67,952][528,1085]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[67,952][528,1085]"><node index="0" text="" resource-id="com.google.android.documentsui:id/icon" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[67,952][197,1085]"><node index="0" text="" resource-id="com.google.android.documentsui:id/icon_mime_sm" class="android.widget.ImageView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[92,977][175,1060]" /></node><node index="1" text="1DMP" resource-id="android:id/title" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[197,992][304,1045]" /></node></node></node></node></node></node></node></node></node><node index="2" text="" resource-id="com.google.android.documentsui:id/drawer_edge" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][33,2072]" /></node><node index="2" text="" resource-id="com.google.android.documentsui:id/container_save" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]"><node NAF="true" index="0" text="" resource-id="com.google.android.documentsui:id/pick_button_overlay" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]" /><node index="1" text="USE THIS FOLDER" resource-id="android:id/button1" class="android.widget.Button" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="true" enabled="false" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]" /></node></node></node></node></node></node></node></node></node></node><node index="1" text="" resource-id="android:id/statusBarBackground" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,145]" /><node index="2" text="" resource-id="android:id/navigationBarBackground" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]" /></node></hierarchy>
XML

# The confirmation SAF raises after USE THIS FOLDER, in DocumentsUI wording.
cat >"$TMP/allow.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node text="Allow 3dmr to access files in 1DMP?" resource-id="android:id/alertTitle" class="android.widget.TextView" package="com.android.documentsui" content-desc="" clickable="false" enabled="true" bounds="[66,900][1014,1000]" /><node text="CANCEL" resource-id="android:id/button2" class="android.widget.Button" package="com.android.documentsui" content-desc="" clickable="true" enabled="true" bounds="[600,2000][750,2100]" /><node text="ALLOW" resource-id="android:id/button1" class="android.widget.Button" package="com.android.documentsui" content-desc="" clickable="true" enabled="true" bounds="[750,2000][1000,2100]" /></hierarchy>
XML

# Verbatim from run 53164416184: inside 1DMP (1), where USE THIS FOLDER is enabled
# but reports bounds [0,0][0,0], so the tap has to come from the bottom bar.
cat >"$TMP/saf-inside.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/action_bar_root" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="android:id/content" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/coordinator_layout" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/drawer_layout" class="androidx.drawerlayout.widget.DrawerLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/app_bar" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,618]"><node index="0" text="" resource-id="com.google.android.documentsui:id/collapsing_toolbar" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,618]"><node index="0" text="" resource-id="" class="android.widget.ScrollView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,618]"><node index="0" text="" resource-id="com.google.android.documentsui:id/directory_header" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,321][1080,618]"><node index="0" text="" resource-id="com.google.android.documentsui:id/horizontal_breadcrumb" class="androidx.recyclerview.widget.RecyclerView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="true" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,321][1080,453]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,321][509,453]"><node index="0" text="sdk_gphone_x86_64" resource-id="com.google.android.documentsui:id/breadcrumb_text" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,321][443,453]" /><node index="1" text="" resource-id="com.google.android.documentsui:id/breadcrumb_arrow" class="android.widget.ImageView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[443,354][509,420]" /></node><node index="1" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[509,321][792,453]"><node index="0" text="Download" resource-id="com.google.android.documentsui:id/breadcrumb_text" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[509,321][726,453]" /><node index="1" text="" resource-id="com.google.android.documentsui:id/breadcrumb_arrow" class="android.widget.ImageView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[726,354][792,420]" /></node><node index="2" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[792,321][1024,453]"><node index="0" text="1DMP (1)" resource-id="com.google.android.documentsui:id/breadcrumb_text" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[792,321][1024,453]" /></node></node><node index="2" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,453][1014,618]"><node index="0" text="FILES IN 1DMP (1)" resource-id="com.google.android.documentsui:id/header_title" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,453][882,618]" /><node index="1" text="" resource-id="com.google.android.documentsui:id/sub_menu" class="androidx.appcompat.widget.LinearLayoutCompat" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[882,469][1014,601]"><node index="0" text="" resource-id="com.google.android.documentsui:id/sub_menu_list" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="List view" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[882,469][1014,601]" /></node></node></node></node><node index="1" text="" resource-id="com.google.android.documentsui:id/toolbar_background_layout" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,321]" /><node index="2" text="" resource-id="com.google.android.documentsui:id/toolbar" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[22,167][1058,299]"><node index="0" text="1DMP (1)" resource-id="" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[66,196][299,270]" /><node index="1" text="" resource-id="" class="androidx.appcompat.widget.LinearLayoutCompat" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[662,167][1058,299]"><node index="0" text="" resource-id="com.google.android.documentsui:id/option_menu_create_dir" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="New folder" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[662,167][794,299]" /><node index="1" text="" resource-id="com.google.android.documentsui:id/option_menu_sort" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="Sort by..." checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[794,167][926,299]" /><node index="2" text="" resource-id="" class="android.widget.ImageView" package="com.google.android.documentsui" content-desc="More options" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="true" password="false" selected="false" bounds="[926,167][1058,299]" /></node></node></node></node><node index="1" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/container_search_fragment" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]" /><node index="1" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/container_directory" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/refresh_layout" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="com.google.android.documentsui:id/dir_list" class="androidx.recyclerview.widget.RecyclerView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][1080,2072]"><node index="0" text="" resource-id="android:id/empty" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[55,618][1025,1572]"><node index="0" text="" resource-id="com.google.android.documentsui:id/content" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[55,618][1025,1572]"><node index="0" text="" resource-id="com.google.android.documentsui:id/artwork" class="android.widget.ImageView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[55,687][1025,1375]" /><node index="1" text="No items" resource-id="com.google.android.documentsui:id/message" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[55,1444][1025,1503]" /></node></node></node></node></node></node></node><node index="2" text="" resource-id="com.google.android.documentsui:id/drawer_edge" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,145][33,2072]" /></node><node index="2" text="" resource-id="com.google.android.documentsui:id/container_save" class="android.view.ViewGroup" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]"><node index="0" text="USE THIS FOLDER" resource-id="android:id/button1" class="android.widget.Button" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]" /></node></node></node></node></node></node></node></node></node></node><node index="1" text="" resource-id="android:id/statusBarBackground" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,145]" /><node index="2" text="" resource-id="android:id/navigationBarBackground" class="android.view.View" package="com.google.android.documentsui" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]" /></node></hierarchy>
XML

# The app's own objection after a grant that missed, verbatim from dumps/
# storage-after.xml of run 53280476345 (err_access_to_x_was_granted_need_y_access).
cat >"$TMP/regrant.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[28,700][1052,1653]"><node index="0" text="" resource-id="" class="android.widget.LinearLayout" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,744][1008,1609]"><node index="0" text="" resource-id="android:id/content" class="android.widget.FrameLayout" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,744][1008,1609]"><node index="0" text="" resource-id="" class="android.view.ViewGroup" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,744][1008,1609]"><node index="0" text="" resource-id="com.turbr00t.dmr4:id/contentScrollView" class="android.widget.ScrollView" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,788][1008,1433]"><node index="0" text="Error!" resource-id="com.turbr00t.dmr4:id/alertTitle" class="android.widget.TextView" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,802][1008,900]" /><node index="1" text="Access to /storage/emulated/0/Download/1DMP (1) directory was granted but access to /storage/emulated/0/Download/1DMP directory is required. Do you want to grant access again?&#10;&#10;Click TUTORIAL button to view tutorial" resource-id="com.turbr00t.dmr4:id/content" class="android.widget.TextView" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[72,900][1008,1419]" /></node><node index="1" text="TUTORIAL" resource-id="com.turbr00t.dmr4:id/buttonDefaultNeutral" class="android.widget.TextView" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[105,1455][353,1587]" /><node index="2" text="NO" resource-id="com.turbr00t.dmr4:id/buttonDefaultNegative" class="android.widget.TextView" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[579,1455][777,1587]" /><node index="3" text="YES" resource-id="com.turbr00t.dmr4:id/buttonDefaultPositive" class="android.widget.TextView" package="com.turbr00t.dmr4" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[777,1455][975,1587]" /></node></node></node></node></hierarchy>
XML

# The allow dialog naming a folder the app did not ask for: what run 53280476345
# actually answered when the picker was inside "1DMP (1)".
sed 's/access files in 1DMP?/access files in 1DMP (1)?/' "$TMP/allow.xml" >"$TMP/allow-other.xml"

# The same picker state as saf-inside.xml, inside the folder the app asks for. The
# "(1)" in saf-inside.xml is what the picker creates next to an existing 1DMP, so the
# two fixtures differ only in the name - one is a grant, the other is the bug.
sed 's/1DMP (1)/1DMP/g' "$TMP/saf-inside.xml" >"$TMP/saf-inside-1dmp.xml"

# SAF at Download with the folder listed but USE THIS FOLDER still refused: the state
# run 53283589347 was in when eight `input tap`s on the card changed nothing.
cat >"$TMP/saf-root-row.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node text="Can't use this folder" resource-id="com.google.android.documentsui:id/dir_header" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" clickable="false" enabled="true" bounds="[66,660][1014,700]" /><node text="1DMP" resource-id="android:id/title" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" clickable="false" enabled="true" bounds="[197,992][304,1045]" /><node text="CREATE NEW FOLDER" resource-id="com.google.android.documentsui:id/create_folder" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" clickable="true" enabled="true" bounds="[200,780][900,840]" /><node text="USE THIS FOLDER" resource-id="android:id/button1" class="android.widget.Button" package="com.google.android.documentsui" content-desc="" clickable="false" enabled="false" bounds="[0,2092][1080,2191]" /></hierarchy>
XML

# The same screen with no folder listed at all: the harness must let the picker create
# it rather than `mkdir` one it cannot open.
sed 's/<node text="1DMP" [^>]*\/>//' "$TMP/saf-root-row.xml" >"$TMP/saf-root-empty.xml"

cat >"$TMP/folder-dialog.xml" <<'XML'
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node text="New folder" resource-id="android:id/alertTitle" class="android.widget.TextView" package="com.google.android.documentsui" content-desc="" clickable="false" enabled="true" bounds="[66,700][1014,800]" /><node text="1DMP" resource-id="android:id/edit" class="android.widget.EditText" package="com.google.android.documentsui" content-desc="" clickable="true" enabled="true" bounds="[66,820][1014,940]" /><node text="CANCEL" resource-id="android:id/button2" class="android.widget.Button" package="com.google.android.documentsui" content-desc="" clickable="true" enabled="true" bounds="[600,1500][750,1600]" /><node text="OK" resource-id="android:id/button1" class="android.widget.Button" package="com.google.android.documentsui" content-desc="" clickable="true" enabled="true" bounds="[750,1500][1000,1600]" /></hierarchy>
XML

# A malformed fixture parses to nothing, and ui-confirm then answers "no control"
# for every query - which reads exactly like a screen that offers none.
for fixture in grant main settings picker allow allow-other download-root saf-inside \
               saf-inside-1dmp regrant saf-root-row saf-root-empty folder-dialog; do
  if python3 -c "import sys, xml.etree.ElementTree as E; E.parse(sys.argv[1])" "$TMP/$fixture.xml" 2>/dev/null; then
    ok "fixture parses: $fixture.xml"
  else
    bad "fixture parses: $fixture.xml"
  fi
done

# --------------------------------------------------------------------------- replay

# The harness reaches the emulator only through these, so the replay swaps them out.
DUMP_QUEUE=()
dump_ui() {
  local name="$1"
  if [ "${#DUMP_QUEUE[@]}" -gt 0 ]; then
    DUMP=$(cat "${DUMP_QUEUE[0]}" 2>/dev/null || true)
    DUMP_QUEUE=("${DUMP_QUEUE[@]:1}")
  fi
  [ -n "$DUMP" ] && printf '%s' "$DUMP" >"$DUMPS/$name.xml"
  return 0
}
shot() { :; }
sleep() { :; }
tap_at() { echo "tap $*" >>"$TMP/taps"; }
press_at() { echo "hold $*" >>"$TMP/taps"; }
press_dpad() { echo "key 20" >>"$TMP/taps"; }
foreground() { echo "Window{1 u0 $PKG/idm.internet.download.manager.MainActivity}"; }
start_activity() { echo "Status: ok"; }
adb() {
  case "$*" in
    "shell wm size"*) echo "Physical size: 1080x2340" ;;
    *) : ;;
  esac
}

# --------------------------------------------------------------------------- ui-confirm

dialog=$(cat "$TMP/grant.xml")

point=$(printf '%s' "$dialog" | python3 "$CONFIRM" yes 2>/dev/null || true)
check_has "ui-confirm finds the YES button" "$point" "876 1521"

point=$(printf '%s' "$dialog" | python3 "$CONFIRM" SELECT CONTINUE NEXT SKIP ALLOW AGREE ACCEPT WAIT OK 2>/dev/null || true)
check_empty "the old control list cannot answer the grant dialog" "$point"

# The grant is judged by the folder names in the dumps, so the queries that read them
# are checked here: the picker's own name, the name the allow dialog grants, and the
# app's "granted X but Y is required" answer.
check_has "ui-confirm reads the folder the picker shows" \
  "$(python3 "$CONFIRM" --folder <"$TMP/saf-inside.xml" 2>/dev/null || true)" "1DMP (1)"
check_has "ui-confirm reads the folder the app asked for" \
  "$(python3 "$CONFIRM" --folder <"$TMP/saf-inside-1dmp.xml" 2>/dev/null || true)" "1DMP"
check_has "ui-confirm reads the folder the allow dialog grants" \
  "$(python3 "$CONFIRM" --access-folder <"$TMP/allow.xml" 2>/dev/null || true)" "1DMP"
check_has "ui-confirm reads a grant for another folder" \
  "$(python3 "$CONFIRM" --access-folder <"$TMP/allow-other.xml" 2>/dev/null || true)" "1DMP (1)"
check_has "ui-confirm reads the app's objection" \
  "$(python3 "$CONFIRM" --access-mismatch <"$TMP/regrant.xml" 2>/dev/null || true)" \
  "granted=/storage/emulated/0/Download/1DMP (1) required=/storage/emulated/0/Download/1DMP"

# --------------------------------------------------------------------------- main_screen

DUMP_QUEUE=("$TMP/grant.xml")
DETAIL=""
test_main_screen
check_rc "main_screen fails while the grant dialog is up" 1 $?
check_has "main_screen names the dialog" "$DETAIL" "grant dialog is up"

DUMP_QUEUE=("$TMP/picker.xml")
DETAIL=""
test_main_screen
check_rc "main_screen fails while the folder picker is up" 1 $?

DUMP_QUEUE=("$TMP/main.xml")
DETAIL=""
test_main_screen
check_rc "main_screen passes on the download list" 0 $?

# --------------------------------------------------------------------------- storage_grant

# The whole flow against the real dumps: the dialog is answered, SAF opens on
# Download, the folder is entered, USE THIS FOLDER turns live, then allow.
SAF_GRANTED=0
: >"$TMP/taps"
DUMP_QUEUE=("$TMP/grant.xml" "$TMP/picker.xml" "$TMP/picker.xml" "$TMP/allow.xml" "$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant drives the dialog and the picker" 0 $?
check_has "storage_grant reports the grant" "$DETAIL" "granted Download/1DMP"
check_has "storage_grant tapped YES" "$(cat "$TMP/taps")" "876 1521"
check_has "storage_grant pressed USE THIS FOLDER" "$(cat "$TMP/taps")" "800 2150"
check_has "storage_grant pressed allow" "$(cat "$TMP/taps")" "875 2050"

# A YES that changes nothing has to fail rather than be reported as granted.
DUMP_QUEUE=("$TMP/grant.xml" "$TMP/grant.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant fails when the dialog survives YES" 1 $?
check_has "storage_grant names the surviving dialog" "$DETAIL" "survived the YES tap"

# Already granted on a later run: no dialog, no picker.
DUMP_QUEUE=("$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant passes when nothing asks for the grant" 0 $?
check_has "storage_grant says already granted" "$DETAIL" "already granted"

# The picker opens on Download, where SAF refuses the grant itself: USE THIS FOLDER is
# disabled with empty bounds and the folder row is listed but not clickable, so the
# row has to be tapped first. This is the state run 53162668493 stopped in.
: >"$TMP/taps"
SAF_GRANTED=0
DUMP_QUEUE=("$TMP/download-root.xml" "$TMP/download-root.xml" "$TMP/picker.xml" \
            "$TMP/allow.xml" "$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant enters the folder before pressing the button" 0 $?
check_has "storage_grant grants from the Download root" "$DETAIL" "granted Download/1DMP"
check_has "storage_grant tapped the 1DMP row" "$(cat "$TMP/taps")" "297 1018"
check_has "storage_grant pressed USE THIS FOLDER" "$(cat "$TMP/taps")" "800 2150"

# The state run 53164416184 stopped in: the folder is open and the button is enabled
# with no bounds, so the bottom bar is tapped instead of a coordinate from the dump.
# The fixture is that dump with the name the app asked for; run 53164416184 was inside
# "1DMP (1)" and the harness reported that grant as Download/1DMP, which is the bug
# the next case covers.
: >"$TMP/taps"
SAF_GRANTED=0
DUMP_QUEUE=("$TMP/saf-inside-1dmp.xml" "$TMP/saf-inside-1dmp.xml" "$TMP/allow.xml" "$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant presses the bottom bar for an unpositioned button" 0 $?
check_has "storage_grant grants from inside the folder" "$DETAIL" "granted Download/1DMP"
check_has "storage_grant tapped the bottom bar" "$(cat "$TMP/taps")" "540 2141"

# Run 53280476345: the harness's own mkdir had created Download/1DMP, "create new
# folder" then answered with "1DMP (1)", and the run reported "granted Download/1DMP"
# while the app showed err_access_to_x_was_granted_need_y_access. The picker is inside
# a duplicate here, so no allow tap may be made at all.
: >"$TMP/taps"
DUMP_QUEUE=()
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do DUMP_QUEUE+=("$TMP/saf-inside.xml"); done
DUMP_QUEUE+=("$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant refuses a duplicate folder the picker created" 1 $?
check_empty "storage_grant never taps allow inside 1DMP (1)" \
  "$(grep -F '875 2050' "$TMP/taps" || true)"

# The allow dialog is the last place the wrong folder can be caught: it names what it
# is granting, and that name is what the report has to carry.
: >"$TMP/taps"
SAF_GRANTED=0
DUMP_QUEUE=("$TMP/picker.xml" "$TMP/picker.xml" "$TMP/allow-other.xml" "$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant fails when the allow dialog names another folder" 1 $?
check_has "storage_grant names both folders" "$DETAIL" "granted Download/1DMP (1), the app asked for Download/1DMP"

# The app's objection on screen is the app saying the grant missed, so it fails even
# though no dialog and no picker are up (that combination used to read as "already
# granted").
DUMP_QUEUE=("$TMP/regrant.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant fails on the app's grant-again dialog" 1 $?
check_has "storage_grant quotes the app's objection" "$DETAIL" \
  "granted=/storage/emulated/0/Download/1DMP (1) required=/storage/emulated/0/Download/1DMP"

# A picker that closes without an allow tap is not a grant.
DUMP_QUEUE=("$TMP/picker.xml" "$TMP/main.xml" "$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant fails when the picker closes without an allow tap" 1 $?
check_has "storage_grant says no allow tap happened" "$DETAIL" "without an allow tap"

# A picker that never reaches the button has to fail, not report a grant.
SAF_GRANTED=0
DUMP_QUEUE=("$TMP/download-root.xml" "$TMP/download-root.xml" "$TMP/download-root.xml" \
            "$TMP/download-root.xml" "$TMP/download-root.xml" "$TMP/download-root.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant fails when the picker never reaches the button" 1 $?
check_has "storage_grant names the open picker" "$DETAIL" "folder picker is still open"

# "create new folder" on a name that is already listed is what produced "1DMP (1)",
# so the fallback has to decline and leave the row tap to the caller.
DUMP=$(cat "$TMP/download-root.xml")
saf_create_folder
check_rc "saf_create_folder declines when the folder is already listed" 1 $?

DUMP=$(cat "$TMP/main.xml")
saf_create_folder
check_rc "saf_create_folder declines when the screen offers no create control" 1 $?

# Run 53283589347: the folder is listed, `input tap` on its card does nothing, and the
# harness repeated the same tap until it ran out of attempts. The entry has to escalate
# - tap, held press, D-pad - before it gives up.
: >"$TMP/taps"
DUMP_QUEUE=()
for _ in 1 2 3 4 5 6 7; do DUMP_QUEUE+=("$TMP/saf-root-row.xml"); done
DUMP_QUEUE+=("$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant gives up on a row that never opens" 1 $?
check_has "storage_grant taps the row first" "$(cat "$TMP/taps")" "tap 250 1018"
check_has "storage_grant escalates to a held press" "$(cat "$TMP/taps")" "hold 250 1018"
check_has "storage_grant escalates to the D-pad" "$(cat "$TMP/taps")" "key 20"

# With no folder listed, the picker creates it - that both makes and enters the folder,
# which a `mkdir` cannot do.
: >"$TMP/taps"
SAF_GRANTED=0
DUMP_QUEUE=("$TMP/saf-root-empty.xml" "$TMP/saf-root-empty.xml" "$TMP/folder-dialog.xml" \
            "$TMP/saf-inside-1dmp.xml" "$TMP/saf-inside-1dmp.xml" "$TMP/allow.xml" "$TMP/main.xml")
DETAIL=""
test_storage_grant
check_rc "storage_grant creates a missing folder through the picker" 0 $?
check_has "storage_grant reports the grant" "$DETAIL" "granted Download/1DMP"
check_has "storage_grant tapped CREATE NEW FOLDER" "$(cat "$TMP/taps")" "550 810"
check_has "storage_grant tapped OK on the name dialog" "$(cat "$TMP/taps")" "875 1550"


# --------------------------------------------------------------------------- run_screen_test

start_activity() {
  echo "Starting: Intent { cmp=$PKG/idm.internet.download.manager.Downloader }"
  echo "Warning: Activity not started, its current task has been brought to the front"
  echo "Status: ok"
}
DUMP=$(cat "$TMP/main.xml")
DUMP_QUEUE=("$TMP/main.xml")
DETAIL=""
SKIP_REASON=""
run_screen_test downloader "idm.internet.download.manager.Downloader"
check_rc "an activity that was not started is skipped, not passed" 0 $?
check_has "the skip names the reason" "$SKIP_REASON" "was not started"

start_activity() { echo "Status: ok"; }
DUMP=$(cat "$TMP/main.xml")
DUMP_QUEUE=("$TMP/main.xml")
DETAIL=""
SKIP_REASON=""
run_screen_test downloader "idm.internet.download.manager.Downloader"
check_rc "an unchanged screen fails instead of passing" 1 $?
check_has "the failure names the stage" "$DETAIL" "did not change after"

DUMP=$(cat "$TMP/main.xml")
DUMP_QUEUE=("$TMP/settings.xml")
DETAIL=""
SKIP_REASON=""
run_screen_test settings "acr.browser.lightning.activity.SettingsActivity"
check_rc "a screen that changed passes" 0 $?

DUMP=$(cat "$TMP/main.xml")
DUMP_QUEUE=("$TMP/grant.xml")
DETAIL=""
SKIP_REASON=""
run_screen_test settings "acr.browser.lightning.activity.SettingsActivity"
check_rc "a screen under the storage prompt fails" 1 $?

# --------------------------------------------------------------------------- junit timings

# A fixed clock: the runner's clock stepped under the first version of this test
# (0.610s for a 1500ms gap), so wall-clock arithmetic here is not reproducible.
FIXED_MS=1000000
now_ms() { echo "$FIXED_MS"; }

RESULT_NAMES=()
RESULT_STATUS=()
RESULT_DETAIL=()
RESULT_MS=()
TEST_STARTED=$((FIXED_MS - 1500))
record timed PASS "elapsed"
TEST_STARTED=0
record instant PASS "no timer"
write_junit
check_has "junit carries a per-test time" "$(cat "$JUNIT")" 'name="timed" time="1.500"'
check_has "junit carries a suite time" "$(cat "$JUNIT")" 'tests="2"'
if python3 -c "import xml.etree.ElementTree as E,sys; E.parse(sys.argv[1])" "$JUNIT" 2>/dev/null; then
  ok "junit parses as XML"
else
  bad "junit parses as XML"
fi
if python3 - "$JUNIT" <<'PY'
import sys, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
times = [float(c.get("time")) for c in root]
assert times == [1.5, 0.0], times
assert float(root.get("time")) == 1.5, root.get("time")
PY
then ok "junit timings are numeric and add up"; else bad "junit timings are numeric and add up"; fi

write_report
check_has "report has a Time column" "$(cat "$REPORT")" "| # | Test | Result | Time | Detail |"

# --------------------------------------------------------------------------- verdict

echo ""
echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
