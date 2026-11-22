#!/usr/bin/env bash
# c12: turn the Release build (c11.app in the c12-release derived data) into
# c12.app and install it in /Applications. It names the app c12, gives it the
# bundle ID com.stage11.c11.c12 (its own socket, session and terminal core,
# apart from c11 and every dev build) and re-signs it ad hoc, keeping the
# entitlements. It quits the installed c12, and only c12, before replacing it.
#
#   scripts/c12-install.sh [--no-launch]
set -euo pipefail

DERIVED="${C12_RELEASE_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/c12-release}"
BUILT="$DERIVED/Build/Products/Release/c11.app"
DEST="${C12_INSTALL_PATH:-/Applications/c12.app}"
BUNDLE_ID="com.stage11.c11.c12"
NAME="c12"
LAUNCH=1
[[ "${1:-}" == "--no-launch" ]] && LAUNCH=0

if [[ ! -d "$BUILT" ]]; then
  echo "error: no Release build at $BUILT; build it first (C12.md, Release build)" >&2
  exit 1
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/c12-install.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
ditto "$BUILT" "$APP"

PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$PLIST"
for key in CFBundleName CFBundleDisplayName; do
  /usr/libexec/PlistBuddy -c "Set :$key $NAME" "$PLIST" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :$key string $NAME" "$PLIST"
done

/usr/bin/codesign --force --sign - --timestamp=none \
  --preserve-metadata=entitlements,requirements,flags,runtime "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"

# Quit the installed c12 (whatever bundle ID it was built with), never c11.
if [[ -d "$DEST" ]]; then
  OLD_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null || true)"
  case "$OLD_ID" in
    com.stage11.c11.c12|com.stage11.c11.debug.c12)
      osascript -e "tell application id \"$OLD_ID\" to quit" >/dev/null 2>&1 || true
      for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "$DEST/Contents/" >/dev/null || break
        sleep 0.5
      done
      # Its own helpers (terminal core) run from inside its bundle. Match the
      # executable, not the command line: a PATH or argument naming the bundle
      # (an agent's notify hook, a tmux server started with that PATH) is
      # not c12's, and killing a tmux server ended every Agora durable agent.
      ps -axo pid=,comm= | while read -r pid exe; do
        case "$exe" in "$DEST/Contents/"*) kill "$pid" 2>/dev/null || true ;; esac
      done
      ;;
    *)
      echo "error: $DEST has bundle ID '$OLD_ID', not c12's; not replacing it" >&2
      exit 1
      ;;
  esac
  rm -rf "$DEST"
fi

ditto "$APP" "$DEST"
echo "installed $DEST ($BUNDLE_ID, $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/Contents/Info.plist"))"
if [[ "$LAUNCH" == 1 ]]; then
  open "$DEST"
fi
