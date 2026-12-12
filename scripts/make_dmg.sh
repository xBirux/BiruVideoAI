#!/usr/bin/env bash
# Builds build/BiruVideoAI-<version>.dmg from build/BiruVideoAI.app (run `make app` first,
# or use `make dmg`, which does).
#
# Signing:
#   - With a "Developer ID Application" certificate in the keychain: hardened runtime +
#     secure timestamp, and the DMG is signed too.
#   - Without one: ad-hoc signature, and the DMG only works on this Mac.
#     DMG_FORCE_RUNTIME=1 adds the hardened runtime to the ad-hoc signature (for testing).
# Notarization: if the notarytool keychain profile "BiruVideoAI" exists
# (xcrun notarytool store-credentials BiruVideoAI), the DMG is notarized and stapled.
#
# Background art: Resources/DMG/background.svg, rendered with
#   swift scripts/render_svg.swift Resources/DMG/background.svg Resources/DMG/background.png 640 400
#   swift scripts/render_svg.swift Resources/DMG/background.svg Resources/DMG/background@2x.png 1280 800
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP="$ROOT/build/BiruVideoAI.app"
VOLUME="BiruVideoAI"
PROFILE="BiruVideoAI"
PY="$ROOT/tools/.venv/bin/python"
WORK="$ROOT/build/dmg-work"

[ -d "$APP" ] || { echo "error: no existe $APP; ejecuta primero 'make app'." >&2; exit 1; }
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
SHORT="${VERSION%.0}"
DMG="$ROOT/build/BiruVideoAI-$SHORT.dmg"

# 1. dmgbuild in the project venv.
if ! "$PY" -c "import dmgbuild" 2>/dev/null; then
    [ -x "$PY" ] || uv venv "$ROOT/tools/.venv" --python 3.11
    uv pip install --python "$PY" -r "$ROOT/tools/requirements-dmg.txt"
fi

# 2. Stage a clean copy outside the (cloud-synced) project folder: file-provider and
#    Finder extended attributes must not end up inside the signed bundle.
STAGE="$(mktemp -d -t biruvideoai-dmg)"
trap 'rm -rf "$STAGE"' EXIT
ditto --norsrc --noextattr --noqtn "$APP" "$STAGE/BiruVideoAI.app"
xattr -cr "$STAGE/BiruVideoAI.app"
SIGNED="$STAGE/BiruVideoAI.app"

# 3. Signing certificate.
CERT="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -n 1)"
if [ -n "$CERT" ]; then
    MODE="Developer ID ($CERT)"
    codesign --force --options runtime --timestamp --sign "$CERT" "$SIGNED"
else
    MODE="ad-hoc (solo este Mac)"
    if [ "${DMG_FORCE_RUNTIME:-0}" = "1" ]; then
        codesign --force --options runtime --sign - "$SIGNED"
    else
        codesign --force --sign - "$SIGNED"
    fi
fi
codesign --verify --deep --strict "$SIGNED"

# 4. Assets: retina background TIFF and a full-size volume icon.
rm -rf "$WORK"
mkdir -p "$WORK/VolumeIcon.iconset"
tiffutil -cathidpicheck "$ROOT/Resources/DMG/background.png" "$ROOT/Resources/DMG/background@2x.png" \
    -out "$WORK/background.tiff" >/dev/null 2>&1
swift "$ROOT/scripts/render_app_icon.swift" "$SIGNED" "$WORK/png" 16 32 64 128 256 512 1024 >/dev/null
for s in 16 32 128 256 512; do
    cp "$WORK/png/icon_$s.png" "$WORK/VolumeIcon.iconset/icon_${s}x${s}.png"
    cp "$WORK/png/icon_$((s * 2)).png" "$WORK/VolumeIcon.iconset/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$WORK/VolumeIcon.iconset" -o "$WORK/VolumeIcon.icns"

# 5. Leftovers from an earlier run.
if [ -d "/Volumes/$VOLUME" ]; then hdiutil detach "/Volumes/$VOLUME" -force >/dev/null || true; fi
rm -f "$DMG"

# 6. Build the DMG (no Finder scripting: dmgbuild writes the window layout itself).
"$PY" -m dmgbuild -s "$ROOT/tools/dmg_settings.py" \
    -D app="$SIGNED" -D background="$WORK/background.tiff" -D volume_icon="$WORK/VolumeIcon.icns" \
    "$VOLUME" "$DMG" >/dev/null

# 7. Sign, notarize, staple.
NOTARIZED="no"
if [ -n "$CERT" ]; then
    codesign --force --timestamp --sign "$CERT" "$DMG"
    if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
        echo "Enviando a notarizar a Apple (puede tardar unos minutos)…"
        xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
        xcrun stapler staple "$DMG"
        spctl -a -t open --context context:primary-signature -v "$DMG"
        NOTARIZED="sí"
    fi
fi
rm -rf "$WORK"

echo
echo "Instalador: $DMG"
echo "Firma:      $MODE"
echo "Notarizado: $NOTARIZED"
if [ -z "$CERT" ]; then
    echo "AVISO: firmado en local; este DMG solo funcionará en este Mac."
    echo "       Para repartirlo crea el certificado «Developer ID Application» en Xcode"
    echo "       (Ajustes → Cuentas → Gestionar certificados) y vuelve a ejecutar 'make dmg'."
elif [ "$NOTARIZED" = "no" ]; then
    echo "AVISO: sin notarizar; en otros Macs aparecerá un aviso de Gatekeeper."
    echo "       Guarda una vez tus credenciales con: xcrun notarytool store-credentials $PROFILE"
fi
