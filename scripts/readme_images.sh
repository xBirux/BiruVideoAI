#!/bin/bash
# Regenerates the README pictures in docs/images/ from a video, without touching
# the screen: the app's hidden --ui-demo mode puts its own window in each state
# and `screencapture -l` grabs only that window. Needs `make app` first.
#
# Usage: scripts/readme_images.sh <video>
# The defaults suit the Sintel trailer (durian.blender.org, CC BY 3.0); with
# another video set START (where the captured preview window starts, s; pick a
# bright shot that lasts a few seconds), COMPARE_AT (s) and CROP (x,y,w,h in
# source pixels) to a detailed shot for the before/after picture.
set -euo pipefail

VIDEO=${1:?uso: scripts/readme_images.sh <vídeo>}
START=${START:-30.5}
COMPARE_AT=${COMPARE_AT:-13.4}
CROP=${CROP:-330,62,340,230}
APP=${APP:-build/BiruVideoAI.app}
OUT=${OUT:-docs/images}
# Tests only: stop after the window captures (scripts/tests/test_readme_images.sh).
CAPTURES_ONLY=${CAPTURES_ONLY:-}

[[ -d $APP ]] || { echo "Falta $APP: ejecuta antes 'make app'." >&2; exit 1; }
[[ -f $VIDEO ]] || { echo "No existe el vídeo: $VIDEO" >&2; exit 1; }
VIDEO=$(cd "$(dirname "$VIDEO")" && pwd)/$(basename "$VIDEO")
# A plain path would make AppKit open it as a document and skip the window.
VIDEO_URL=$(python3 -c 'import sys, urllib.parse; print("file://" + urllib.parse.quote(sys.argv[1]))' "$VIDEO")

# Every demo this run starts carries `--ui-demo <url>` on its command line, so the
# cleanup finds them all, including ones whose pid never got reported (an error,
# a timeout).
DEMO_PATTERN=$(python3 -c 'import re, sys; print(re.escape("--ui-demo " + sys.argv[1]))' "$VIDEO_URL")
TMP=$(mktemp -d)
cleanup() {
    pkill -f -- "$DEMO_PATTERN" 2>/dev/null || true
    rm -rf "$TMP"
}
trap cleanup EXIT
mkdir -p "$OUT"

# capture <file> <state> <appearance> <shadow:yes|no> [extra --ui-demo options]
# Retries when the demo reports its window lost the focus (it would be captured
# greyed out).
capture() {
    local attempt
    for attempt in 1 2 3; do
        capture_once "$@" && return 0
        echo "  (ventana inactiva, reintento $attempt)" >&2
    done
    echo "La ventana de la demo no quedó activa ($2)." >&2
    exit 1
}

capture_once() {
    local file=$1 state=$2 appearance=$3 shadow=$4
    shift 4
    local log=$TMP/$file.log
    rm -f "$log"  # `open --stdout` appends: a retry must not read the last attempt's line
    open -n "$APP" --stdout "$log" --stderr "$log" \
        --args --ui-demo "$VIDEO_URL" "$state" --appearance "$appearance" --start "$START" "$@"
    local line=""
    for _ in $(seq 1 600); do
        line=$(grep -m1 '^UIDEMO' "$log" 2>/dev/null || true)
        [[ -n $line ]] && break
        sleep 0.5
    done
    [[ $line == *"window="* ]] || { echo "La demo no llegó a '$state': ${line:-sin respuesta}" >&2; exit 1; }
    local window pid
    window=$(sed -E 's/.*window=([0-9]+).*/\1/' <<<"$line")
    pid=$(sed -E 's/.*pid=([0-9]+).*/\1/' <<<"$line")
    [[ $window != 0 ]] || { echo "La demo no abrió su ventana ($state)." >&2; exit 1; }
    if [[ $line != *"active=true"* ]]; then
        kill "$pid" 2>/dev/null || true
        return 1
    fi
    local flags=(-x -l "$window")
    [[ $shadow == yes ]] || flags+=(-o)
    screencapture "${flags[@]}" "$OUT/$file" || { echo "No se pudo capturar la ventana ($state)." >&2; exit 1; }
    kill "$pid" 2>/dev/null || true
    echo "  $OUT/$file"
}

echo "Capturas de la app…"
capture app.png ready dark yes
capture paso-1-abrir.png loaded dark no
capture paso-2-vista-previa.png ready dark no
capture paso-3-exportar.png exporting dark no
[[ -z $CAPTURES_ONLY ]] || exit 0

echo "Antes y después…"
"$APP/Contents/MacOS/BiruVideoAI" --selftest-preview "$VIDEO" "$TMP/after.mp4" \
    --start "$(python3 -c "print(max(0, $COMPARE_AT - 1))")" --seconds 3 >/dev/null
OFFSET=$(python3 -c "print(min(1, $COMPARE_AT))")
swift scripts/readme_compare.swift "$VIDEO" "$TMP/after.mp4" "$COMPARE_AT" "$OFFSET" "$CROP" \
    "BiruVideoAI ×2 · Anime" "$OUT/antes-despues.png"

echo "Icono e imagen para compartir…"
swift scripts/render_app_icon.swift "$APP" "$TMP" 256 >/dev/null
cp "$TMP/icon_256.png" "$OUT/icono.png"
swift scripts/readme_social.swift "$OUT/icono.png" "$OUT/paso-2-vista-previa.png" "$OUT/social-preview.png"

echo "Listo: $(ls "$OUT" | wc -l | tr -d ' ') imágenes en $OUT/"
