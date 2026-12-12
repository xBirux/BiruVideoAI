#!/usr/bin/env bash
# Assembles build/BiruVideoAI.app (release build, compiled models, ad-hoc signed).
# The SwiftPM product is still called IAUpscaling; the bundle ships it as BiruVideoAI.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/BiruVideoAI.app"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP" build/IAUpscaling.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Models"

cp "$BIN_DIR/IAUpscaling" "$APP/Contents/MacOS/BiruVideoAI"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

for pkg in Models/*.mlpackage; do
    xcrun coremlcompiler compile "$pkg" "$APP/Contents/Resources/Models/"
done
# App icon: Icon Composer package -> Assets.car (Liquid Glass) + AppIcon.icns.
ICON_PLIST="$(mktemp -t biruvideoai-icon).plist"
xcrun actool "$(pwd)/Resources/AppIcon.icon" --compile "$APP/Contents/Resources" \
    --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon \
    --output-partial-info-plist "$ICON_PLIST" >/dev/null
rm -f "$ICON_PLIST"
for f in Assets.car AppIcon.icns; do
    [ -s "$APP/Contents/Resources/$f" ] || { echo "error: actool did not produce $f" >&2; exit 1; }
done

cp Models/LICENSE-Real-ESRGAN.txt Models/LICENSE-Real-CUGAN.txt "$APP/Contents/Resources/"

codesign --force --sign - --deep "$APP"
codesign --verify --deep --strict "$APP"

echo "$(pwd)/$APP"
