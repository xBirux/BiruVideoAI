#!/usr/bin/env bash
# Builds build/BiruVideoAI-<version>.dmg from build/BiruVideoAI.app (run `make app` first,
# or use `make dmg`, which does).
#
# Signing:
#   - With a "Developer ID Application" certificate in the keychain: hardened runtime +
#     secure timestamp, and the DMG is signed too.
#   - Without one: ad-hoc signature, and the DMG only works on this Mac.
#     DMG_FORCE_RUNTIME=1 adds the hardened runtime to the ad-hoc signature (for testing).
#     DEVELOPER_ID=<SHA-1 hash or full name> picks a certificate when there are several.
# Notarization: if the notarytool keychain profile "BiruVideoAI" exists
# (xcrun notarytool store-credentials BiruVideoAI), the DMG is notarized and stapled.
#
# Output names (only a notarized DMG gets the plain name, so a local one is not shared
# by mistake):
#   build/BiruVideoAI-<v>.dmg               notarized, ready to distribute
#   build/BiruVideoAI-<v>-sin-notarizar.dmg Developer ID signed, not notarized
#   build/BiruVideoAI-<v>-solo-este-Mac.dmg ad-hoc signed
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

[ -d "$APP" ] || { echo "error: no existe $APP; ejecuta primero 'make app'." >&2; exit 1; }
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
SHORT="${VERSION%.0}"
DMG_OUT_DIR="${DMG_OUT_DIR:-$ROOT/build}"  # tests write elsewhere so they never touch real DMGs
mkdir -p "$DMG_OUT_DIR"
BASE="$DMG_OUT_DIR/BiruVideoAI-$SHORT"

# 1. dmgbuild in the project venv.
if ! "$PY" -c "import dmgbuild" 2>/dev/null; then
    command -v uv >/dev/null || { echo "error: falta uv para crear el entorno de Python del DMG (brew install uv)." >&2; exit 1; }
    [ -x "$PY" ] || uv venv "$ROOT/tools/.venv" --python 3.11
    uv pip install --python "$PY" -r "$ROOT/tools/requirements-dmg.txt"
fi

# 2. Work outside the (cloud-synced) project folder: file-provider and Finder extended
#    attributes must not end up inside the signed bundle, and the DMG is only moved
#    into build/ once it is finished.
STAGE="$(mktemp -d -t biruvideoai-dmg)"
WORK="$STAGE/work"
trap 'rm -rf "$STAGE"' EXIT
ditto --norsrc --noextattr --noqtn "$APP" "$STAGE/BiruVideoAI.app"
xattr -cr "$STAGE/BiruVideoAI.app"
SIGNED="$STAGE/BiruVideoAI.app"
DMG="$STAGE/BiruVideoAI.dmg"

# Moves the finished DMG to its final name (see the header) and removes older outputs.
publish() {
    rm -f "$BASE.dmg" "$BASE-sin-notarizar.dmg" "$BASE-solo-este-Mac.dmg"
    FINAL="$BASE$1.dmg"
    mv "$DMG" "$FINAL"
}

# 3. Signing certificate, chosen by SHA-1 hash (names can repeat across certificates).
IDENTITIES="$(security find-identity -v -p codesigning)"
if [ -n "${DEVELOPER_ID:-}" ]; then
    CERT_HASH="$(awk -v want="$DEVELOPER_ID" 'index($0, want) && /"Developer ID Application:/ {print $2; exit}' <<<"$IDENTITIES")"
    [ -n "$CERT_HASH" ] || { echo "error: no encuentro el certificado DEVELOPER_ID=$DEVELOPER_ID en el llavero." >&2; exit 1; }
else
    CERT_HASH="$(awk '/"Developer ID Application:/ {print $2; exit}' <<<"$IDENTITIES")"
fi
CERT_NAME="$(awk -v h="$CERT_HASH" '$2 == h {sub(/^[^"]*"/, ""); sub(/"[^"]*$/, ""); print; exit}' <<<"$IDENTITIES")"
if [ -z "$CERT_HASH" ] && security find-identity -p codesigning 2>/dev/null | grep -q '"Developer ID Application:'; then
    echo "AVISO: hay un certificado «Developer ID Application» pero macOS no lo considera válido;" >&2
    echo "       suele faltar el certificado intermedio «Developer ID Certification Authority G2»." >&2
fi
if [ -n "$CERT_HASH" ]; then
    MODE="Developer ID ($CERT_NAME)"
    codesign --force --options runtime --timestamp --sign "$CERT_HASH" "$SIGNED"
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
if [ -d "/Volumes/$VOLUME" ]; then
    hdiutil detach "/Volumes/$VOLUME" >/dev/null 2>&1 || diskutil unmount force "/Volumes/$VOLUME" >/dev/null || true
fi

# 6. Build the DMG (no Finder scripting: dmgbuild writes the window layout itself).
"$PY" -m dmgbuild -s "$ROOT/tools/dmg_settings.py" \
    -D app="$SIGNED" -D background="$WORK/background.tiff" -D volume_icon="$WORK/VolumeIcon.icns" \
    "$VOLUME" "$DMG" >/dev/null

# 7. Sign, notarize, staple.
NOTARIZED="no"
SUFFIX="-solo-este-Mac"
if [ -n "$CERT_HASH" ]; then
    SUFFIX="-sin-notarizar"
    codesign --force --timestamp --sign "$CERT_HASH" "$DMG"
    # A missing profile is the only reason to skip quietly; any other error (network,
    # expired password, a developer agreement to accept) is shown and stops the build.
    HISTORY="$(xcrun notarytool history --keychain-profile "$PROFILE" 2>&1)" && HISTORY_OK=1 || HISTORY_OK=0
    if grep -q "No Keychain password item found" <<<"$HISTORY"; then
        :
    elif [ "$HISTORY_OK" = 0 ] || grep -q "^Error" <<<"$HISTORY"; then
        publish "$SUFFIX"
        echo "$HISTORY" >&2
        echo "error: no he podido usar el perfil de notarización «$PROFILE» (arriba, el motivo que da Apple)." >&2
        echo "       El DMG sin notarizar está en: $FINAL" >&2
        exit 1
    else
        echo "Enviando a notarizar a Apple (puede tardar unos minutos)…"
        RESULT="$(xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait --timeout 1h --output-format json 2>&1)" || true
        SUBMISSION="$(plutil -extract id raw - <<<"$RESULT" 2>/dev/null || true)"
        STATUS="$(plutil -extract status raw - <<<"$RESULT" 2>/dev/null || true)"
        if [ "$STATUS" != "Accepted" ]; then
            publish "$SUFFIX"
            echo "$RESULT" >&2
            [ -n "$SUBMISSION" ] && xcrun notarytool log "$SUBMISSION" --keychain-profile "$PROFILE" >&2
            echo "error: Apple no aceptó la notarización (estado: ${STATUS:-desconocido}); el registro está arriba." >&2
            echo "       El DMG sin notarizar está en: $FINAL" >&2
            exit 1
        fi
        xcrun stapler staple "$DMG"
        xcrun stapler validate "$DMG"
        spctl -a -t open --context context:primary-signature -v "$DMG"
        NOTARIZED="sí"
        SUFFIX=""
    fi
fi
publish "$SUFFIX"

echo
echo "Instalador: $FINAL"
echo "Firma:      $MODE"
echo "Notarizado: $NOTARIZED"
if [ -z "$CERT_HASH" ]; then
    echo "AVISO: firmado en local; este DMG solo funcionará en este Mac."
    echo "       Para repartirlo crea el certificado «Developer ID Application» en Xcode"
    echo "       (Ajustes → Cuentas → Gestionar certificados) y vuelve a ejecutar 'make dmg'."
elif [ "$NOTARIZED" = "no" ]; then
    echo "AVISO: sin notarizar; en otros Macs aparecerá un aviso de Gatekeeper."
    echo "       Guarda una vez tus credenciales con: xcrun notarytool store-credentials $PROFILE"
fi
