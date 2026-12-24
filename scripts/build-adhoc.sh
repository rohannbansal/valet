#!/bin/bash
# Builds Valet the way the DMG will be built: Release, ad hoc signed, no team, no provisioning.
# With a name argument it builds a test copy with its own identity (bundle id, app group, URL scheme, display
# name) that shares nothing with the normal Valet, and that honours VALET_DATA_DIR for its data.
#   scripts/build-adhoc.sh dmgtest <output folder>
#   scripts/build-adhoc.sh release <output folder>     (shipped identity)
# Neither variant has an app group.
# Optional environment, for testing updates: VALET_VERSION, VALET_BUILD (Sparkle compares the build number) and
# VALET_FEED_URL (a local appcast instead of the public one).
set -euo pipefail
kind="${1:?usage: build-adhoc.sh dmgtest|release <output folder>}"
out="${2:?usage: build-adhoc.sh dmgtest|release <output folder>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$out"
touch "$out/.metadata_never_index"

identity=()
case "$kind" in
  dmgtest)
    identity=(
      VALET_BUNDLE_ID=io.github.rohannbansal.valet.dmgtest
      VALET_APP_GROUP=
      VALET_URL_SCHEME=valet-dmgtest
      "VALET_WIDGET_FOLDER=Library/Application Support/Valet-dmgtest/widget"
      "VALET_DISPLAY_NAME=Valet DMGTest"
      SWIFT_ACTIVE_COMPILATION_CONDITIONS=VALET_TESTCOPY
    ) ;;
  release) identity=(VALET_APP_GROUP=) ;;
  *) echo "unknown kind: $kind" >&2; exit 2 ;;
esac

# The test copy never uses the public feed: a local one unless VALET_FEED_URL says otherwise.
[[ "$kind" == dmgtest && -z "${VALET_FEED_URL:-}" ]] && VALET_FEED_URL="http://localhost:8123/appcast.xml"
for v in VALET_VERSION VALET_BUILD VALET_FEED_URL; do
  [[ -n "${!v:-}" ]] && identity+=("$v=${!v}")
done

cd "$root"
xcodegen generate --quiet
derived="$out/DerivedData"
# Xcode refuses an app-group entitlement without a provisioning profile, so build unsigned and sign by hand.
xcodebuild -project Valet.xcodeproj -scheme Valet -configuration Release -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY= "${identity[@]}" build
products="$derived/Build/Products/Release"
app="$products/Valet.app"
appex="$app/Contents/PlugIns/ValetWidgets.appex"

# Entitlements with the build settings filled in. An ad hoc build has no team, and the system refuses (and kills
# the widget for) an app group not prefixed by the signer's team ID, so these builds carry no app-group entitlement
# and an empty ValetAppGroup: the app and widget meet in the fallback folder only.
setting() { # name: the override if there is one, else the default in project.yml
  local v; for v in "${identity[@]}"; do [[ "$v" == "$1="* ]] && { echo "${v#*=}"; return; }; done
  xcodebuild -project Valet.xcodeproj -scheme Valet -configuration Release -showBuildSettings 2>/dev/null \
    | sed -n "s/^[[:space:]]*$1 = //p" | head -n 1
}
folder="$(setting VALET_WIDGET_FOLDER)"
[ -n "$folder" ] || { echo "build-adhoc: could not read VALET_WIDGET_FOLDER" >&2; exit 1; }
ent_dir="$out/entitlements"; mkdir -p "$ent_dir"
for t in Valet ValetWidgets; do
  src="$t/$t.entitlements"
  sed -e "s|\$(VALET_WIDGET_FOLDER)|$folder|" "$src" > "$ent_dir/$t.entitlements"
  plutil -remove "com\.apple\.security\.application-groups" "$ent_dir/$t.entitlements"
done
# Inside out: Sparkle's helpers and the framework, the extension, then the app that holds them.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
if [[ -d "$sparkle" ]]; then
  for part in "$sparkle"/Versions/B/XPCServices/*.xpc "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app"; do
    [[ -e "$part" ]] && codesign --force --sign - "$part"
  done
  codesign --force --sign - "$sparkle"
fi
codesign --force --sign - --entitlements "$ent_dir/ValetWidgets.entitlements" "$appex"
codesign --force --sign - --entitlements "$ent_dir/Valet.entitlements" "$app"
codesign --verify --deep --strict "$app"
echo "built: $app"
