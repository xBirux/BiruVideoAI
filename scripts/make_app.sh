#!/usr/bin/env bash
# Assembles build/BiruVideoAI.app (release build, compiled models, ad-hoc signed).
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/BiruVideoAI.app"

# Build cache outside the (cloud-synced) project folder; `make` sets the same default.
SWIFT_SCRATCH="${SWIFT_SCRATCH:-$HOME/Library/Caches/BiruVideoAI/swiftpm}"
swift build -c release --scratch-path "$SWIFT_SCRATCH"
BIN_DIR="$(swift build -c release --scratch-path "$SWIFT_SCRATCH" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Models"

cp "$BIN_DIR/BiruVideoAI" "$APP/Contents/MacOS/BiruVideoAI"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

for pkg in Models/*.mlpackage; do
    xcrun coremlcompiler compile "$pkg" "$APP/Contents/Resources/Models/"
done
# App icon: Icon Composer package -> Assets.car (Liquid Glass) + AppIcon.icns.
ICON_TMP="$(mktemp -d -t biruvideoai-icon)"
trap 'rm -rf "$ICON_TMP"' EXIT
if ! xcrun actool "$(pwd)/Resources/AppIcon.icon" --compile "$APP/Contents/Resources" \
    --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon \
    --output-partial-info-plist "$ICON_TMP/partial.plist" > "$ICON_TMP/actool.log" 2>&1; then
    cat "$ICON_TMP/actool.log" >&2
    echo "error: actool failed" >&2
    exit 1
fi
for f in Assets.car AppIcon.icns; do
    [ -s "$APP/Contents/Resources/$f" ] || { echo "error: actool did not produce $f" >&2; exit 1; }
done

# Nothing shipped may carry this machine's paths: they include the user name (and,
# here, an email in the folder name). Debug-map entries name every object file and
# source path, so strip them before the check.
strip -S "$APP/Contents/MacOS/BiruVideoAI"

cp Models/LICENSE-Real-ESRGAN.txt Models/LICENSE-Real-CUGAN.txt "$APP/Contents/Resources/"
# $HOME, and the checkout itself when it lives elsewhere (another volume, CI).
for leak in "$HOME/" "$(pwd)/"; do
    LC_ALL=C grep -rlaF "$leak" "$APP" >&2 && status=0 || status=$?
    case $status in
        0) echo "error: the files above contain the path $leak" >&2; exit 1 ;;
        1) ;;
        *) echo "error: could not scan $APP for local paths" >&2; exit 1 ;;
    esac
done

codesign --force --sign - --deep "$APP"
codesign --verify --deep --strict "$APP"

echo "$(pwd)/$APP"
