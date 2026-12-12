#!/usr/bin/env bash
# Exercises scripts/readme_images.sh's capture loop without the real app:
# `open` and `screencapture` are shims. The fake `open` starts a stand-in demo
# process (whose command line carries `--ui-demo <url>`, like the real one) and
# writes a UIDEMO line to the --stdout log, as `open --stdout` does (appending).
set -uo pipefail
cd "$(dirname "$0")/../.."
FAILS=0
WORK=$(mktemp -d)
trap 'pkill -f -- "fake-demo-$$" 2>/dev/null; rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bin" "$WORK/App.app/Contents/MacOS"
touch "$WORK/video.mp4"

# FAKE_MODE: inactive-once (first launch reports active=false), error (UIDEMO error),
# ok (always active). Each launch is counted in $WORK/launches.
cat > "$WORK/bin/open" <<EOS
#!/bin/bash
log=""; url=""
while [ \$# -gt 0 ]; do
  case "\$1" in --stdout) log="\$2"; shift;; --ui-demo) url="\$2"; shift;; esac
  shift
done
n=\$(( \$(cat "$WORK/launches" 2>/dev/null || echo 0) + 1 )); echo \$n > "$WORK/launches"
python3 -c 'import time; time.sleep(120)' fake-demo-$$ --ui-demo "\$url" >/dev/null 2>&1 &
pid=\$!
active=true
[ "\$FAKE_MODE" = inactive-once ] && [ \$n = 1 ] && active=false
if [ "\$FAKE_MODE" = error ]; then echo "UIDEMO error: no se pudo abrir" >> "\$log"
else echo "UIDEMO window=42 state=x pid=\$pid active=\$active" >> "\$log"; fi
EOS
cat > "$WORK/bin/screencapture" <<EOS
#!/bin/bash
[ "\$FAKE_CAPTURE" = fail ] && { echo "could not create image from window" >&2; exit 1; }
for last; do :; done
echo png > "\$last"
EOS
chmod +x "$WORK/bin/open" "$WORK/bin/screencapture"

run() { # $1 mode, $2 capture (ok|fail) → exit status of the script
    rm -f "$WORK/launches"; rm -rf "$WORK/out"
    PATH="$WORK/bin:$PATH" FAKE_MODE=$1 FAKE_CAPTURE=$2 APP="$WORK/App.app" OUT="$WORK/out" \
        CAPTURES_ONLY=1 scripts/readme_images.sh "$WORK/video.mp4" > "$WORK/run.log" 2>&1
}
leftovers() { pgrep -f -- "fake-demo-$$" | wc -l | tr -d ' '; }
check() { # $1 name, $2 condition result (0 = pass)
    if [ "$2" = 0 ]; then echo "PASS $1"; else echo "FAIL $1"; sed 's/^/    /' "$WORK/run.log"; FAILS=$((FAILS + 1)); fi
    pkill -f -- "fake-demo-$$" 2>/dev/null; sleep 0.3
}

run inactive-once ok; s=$?
[ $s = 0 ] && [ -s "$WORK/out/app.png" ] && [ "$(cat "$WORK/launches")" = 5 ] && [ "$(leftovers)" = 0 ]
check "un intento con la ventana inactiva se repite y no deja demos abiertas" $?

run ok fail; s=$?
[ $s != 0 ] && [ "$(leftovers)" = 0 ]
check "si screencapture falla, el script falla y no deja demos abiertas" $?

run error ok; s=$?
[ $s != 0 ] && [ "$(leftovers)" = 0 ]
check "si la demo informa de un error, el script falla y no deja demos abiertas" $?

run ok ok; s=$?
[ $s = 0 ] && [ "$(ls "$WORK/out" | wc -l | tr -d ' ')" = 4 ] && [ "$(leftovers)" = 0 ]
check "camino normal: 4 capturas y ninguna demo abierta" $?

echo "$FAILS fallo(s)"
[ $FAILS = 0 ]
