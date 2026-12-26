#!/bin/bash
# AI Meter — build, test, package (and optionally install) on macOS / Apple Silicon.
# Usage: scripts/build.sh [--install] [--skip-tests]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
INSTALL=0; SKIP_TESTS=0
for a in "$@"; do
  case "$a" in --install) INSTALL=1 ;; --skip-tests) SKIP_TESTS=1 ;; esac
done

STAMP="$(date +%Y%m%d-%H%M%S)"
LOGS="$ROOT/build-logs"; mkdir -p "$LOGS"; umask 077
LOG="$LOGS/build-$STAMP.log"
exec > >(tee "$LOG") 2>&1
ln -sf "build-$STAMP.log" "$LOGS/latest.log"

step() { echo; echo "==== $* ===="; }
fail() { echo "BUILD FAILED: $*"; echo "RESULT=FAILED" ; exit 1; }

VERSION="$(tr -d ' \n' < VERSION)"
BUILD="$(date +%Y%m%d.%H%M)"
APP_NAME="AI Meter"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"

step "Environment"
sw_vers || true
echo "arch: $(uname -m)"
sysctl -n machdep.cpu.brand_string 2>/dev/null || true
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
echo "DEVELOPER_DIR=${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null)}"
xcrun swift --version || fail "Swift toolchain not available (install Xcode or Command Line Tools)"
command -v claude >/dev/null 2>&1 && echo "claude CLI: $(claude --version 2>/dev/null | head -1)" || echo "claude CLI: not on PATH for this shell"

step "Build (release)"
xcrun swift build -c release --product AIMeter || fail "swift build AIMeter"
xcrun swift build -c release --product claude-meter-statusline || fail "swift build helper"
BIN="$(xcrun swift build -c release --show-bin-path)"
lipo -archs "$BIN/AIMeter" || true

TEST_RESULT="skipped"
if [ "$SKIP_TESTS" = "0" ]; then
  step "Unit & integration tests"
  if xcrun swift test 2>&1 | tee "$LOGS/tests-$STAMP.log"; then TEST_RESULT="passed"; else TEST_RESULT="FAILED"; fi
  ln -sf "tests-$STAMP.log" "$LOGS/tests-latest.log"
  grep -E "Executed [0-9]+ tests" "$LOGS/tests-$STAMP.log" | tail -1 || true
fi

[ "$TEST_RESULT" != "FAILED" ] || fail "Tests failed"
umask 022
step "Assemble $APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN/AIMeter" "$APP/Contents/MacOS/AIMeter"
cp "$BIN/claude-meter-statusline" "$APP/Contents/Helpers/claude-meter-statusline"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" || fail "Info.plist invalid"
printf 'APPL????' > "$APP/Contents/PkgInfo"

step "Sign (ad-hoc, local use — not notarized)"
codesign --force --sign - --timestamp=none "$APP/Contents/Helpers/claude-meter-statusline" || fail "codesign helper"
codesign --force --sign - --timestamp=none "$APP" || fail "codesign app"
codesign --verify --strict --verbose=2 "$APP" || fail "codesign verify"

step "Real-data self-test (read-only, throwaway database)"
"$APP/Contents/MacOS/AIMeter" --self-test "$LOGS/self-test-$STAMP.json" > /dev/null
SELFTEST=$?
ln -sf "self-test-$STAMP.json" "$LOGS/self-test-latest.json"
echo "self-test exit code: $SELFTEST"
[ "$SELFTEST" = 0 ] || fail "Self-test failed"


step "Helper smoke test"
echo '{"session_id":"build-smoke","model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},"context_window":{"used_percentage":12}}' \
  | CLAUDE_METER_HOME="$(mktemp -d)" "$APP/Contents/Helpers/claude-meter-statusline"

step "Disk image"
DMG="$DIST/AI-Meter-$VERSION.dmg"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" || echo "WARNING: hdiutil failed; .app is still usable"
rm -rf "$STAGE"
ls -la "$DIST"

if [ "$INSTALL" = "1" ]; then
  step "Install to /Applications and launch"
  DEST="/Applications/$APP_NAME.app"
  if [ ! -w /Applications ]; then mkdir -p "$HOME/Applications"; DEST="$HOME/Applications/$APP_NAME.app"; fi
  if [ -e "$DEST" ]; then
    [ "$(plutil -extract CFBundleIdentifier raw "$DEST/Contents/Info.plist")" = "dev.clarry.ClaudeMeter" ] || fail "Unrecognized destination"
    mkdir -p "$ROOT/backups"
    BACKUP="$ROOT/backups/$APP_NAME-$STAMP.app"
    pkill -x AIMeter 2>/dev/null || true
    sleep 1
    mv "$DEST" "$BACKUP" || fail "Cannot move the previous installation"
  fi
  if ! ditto "$APP" "$DEST" || ! codesign --verify --deep --strict "$DEST"; then
    if [ -e "$DEST" ]; then mv "$DEST" "$DIST/failed-$STAMP.app"; fi
    if [ -n "${BACKUP:-}" ]; then mv "$BACKUP" "$DEST"; fi
    fail "Installation failed"
  fi
  echo "installed: $DEST"
  open "$DEST"
  sleep 25
  PID="$(pgrep -x AIMeter | head -1)"
  if [ -n "$PID" ]; then
    echo "running pid $PID"
    echo "Idle resource usage after 25s (ps):"
    ps -o pid,%cpu,%mem,rss,etime,command -p "$PID"
    sleep 30
    echo "After another 30s:"
    ps -o pid,%cpu,%mem,rss,etime,command -p "$PID"
  else
    echo "WARNING: app process not found after launch"
  fi
fi

step "Summary"
echo "version=$VERSION build=$BUILD"
echo "tests=$TEST_RESULT selftest_exit=$SELFTEST"
echo "app=$APP"
echo "dmg=$DMG"
echo "RESULT=OK"
