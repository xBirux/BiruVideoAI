#!/usr/bin/env bash
# Exercises scripts/make_dmg.sh's signing/notarization branches without real signing:
# `security`, `codesign`, `spctl` and `xcrun` (notarytool/stapler) are replaced by shims.
# dmgbuild, hdiutil and the icon renderer run for real. Needs build/BiruVideoAI.app.
set -uo pipefail
cd "$(dirname "$0")/../.."
ROOT="$(pwd)"
FAILS=0
HASH_A="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
HASH_B="BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"

make_shims() { # $1 dir, $2 identities ("none"|"one"|"two"), $3 history ("ok"|"missing"|"agreement"), $4 submit ("Accepted"|"Invalid")
    local d="$1"; mkdir -p "$d"
    {
        echo '#!/bin/bash'
        echo 'if [ "$1" = "find-identity" ]; then'
        case "$2" in
            none) echo '  echo "  1) 1111111111111111111111111111111111111111 \"Apple Development: Test (X)\""; echo "     1 valid identities found"';;
            one)  echo "  echo \"  1) $HASH_A \\\"Developer ID Application: Test Dev (TEAM1)\\\"\"; echo \"     1 valid identities found\"";;
            two)  echo "  echo \"  1) $HASH_A \\\"Developer ID Application: Test Dev (TEAM1)\\\"\"; echo \"  2) $HASH_B \\\"Developer ID Application: Test Dev (TEAM1)\\\"\"; echo \"     2 valid identities found\"";;
        esac
        echo '  exit 0; fi'
        echo 'exec /usr/bin/security "$@"'
    } > "$d/security"
    cat > "$d/codesign" <<EOS
#!/bin/bash
echo "codesign \$*" >> "$d/calls.log"
exit 0
EOS
    printf '#!/bin/bash\necho "spctl $*" >> "%s/calls.log"\nexit 0\n' "$d" > "$d/spctl"
    cat > "$d/xcrun" <<EOS
#!/bin/bash
echo "xcrun \$*" >> "$d/calls.log"
if [ "\$1" = notarytool ] && [ "\$2" = history ]; then
  case "$3" in
    ok) echo "Successfully received submission history."; exit 0;;
    missing) echo "Error: No Keychain password item found for profile: BiruVideoAI" >&2; exit 0;;
    agreement) echo "Error: HTTP status code: 403. A required agreement is missing or has expired." >&2; exit 1;;
  esac
fi
if [ "\$1" = notarytool ] && [ "\$2" = submit ]; then
  echo '{"id":"11111111-2222-3333-4444-555555555555","status":"$4","message":"Processing complete"}'; exit 0
fi
if [ "\$1" = notarytool ] && [ "\$2" = log ]; then echo '{"issues":[{"message":"The binary is not signed."}]}'; exit 0; fi
if [ "\$1" = stapler ]; then exit 0; fi
exec /usr/bin/xcrun "\$@"
EOS
    chmod +x "$d"/*
}

run_case() { # name identities history submit expect_exit expect_dmg expect_text [expect_call]
    local name="$1" d; d="$(mktemp -d -t biru-dmg-test)"
    make_shims "$d" "$2" "$3" "$4"
    mkdir -p "$d/out"
    local out; out="$(PATH="$d:$PATH" DMG_OUT_DIR="$d/out" "$ROOT/scripts/make_dmg.sh" 2>&1)"; local code=$?
    local ok=1
    if [ "$5" = 0 ] && [ $code -ne 0 ]; then ok=0; fi
    if [ "$5" = 1 ] && [ $code -eq 0 ]; then ok=0; fi
    [ -f "$d/out/$6" ] || ok=0
    grep -q -- "$7" <<<"$out" || ok=0
    if [ -n "${8:-}" ]; then grep -q -- "$8" "$d/calls.log" || ok=0; fi
    if [ $ok = 1 ]; then echo "PASS $name"; else
        echo "FAIL $name (exit $code; files: $(cd "$d/out" && ls *.dmg 2>/dev/null | tr "\n" " "))"
        echo "$out" | tail -8 | sed 's/^/    /'; FAILS=$((FAILS + 1)); fi
    rm -rf "$d"
}

V="$(plutil -extract CFBundleShortVersionString raw build/BiruVideoAI.app/Contents/Info.plist)"; V="${V%.0}"
run_case "sin Developer ID → DMG local"        none x        x        0 "BiruVideoAI-$V-solo-este-Mac.dmg" "solo funcionará en este Mac"
run_case "notarizado → nombre definitivo"     one  ok       Accepted 0 "BiruVideoAI-$V.dmg"               "Notarizado: sí"   "codesign .*--sign $HASH_A"
run_case "notarización rechazada → error"     one  ok       Invalid  1 "BiruVideoAI-$V-sin-notarizar.dmg" "The binary is not signed"
run_case "acuerdo pendiente → error visible"  one  agreement x        1 "BiruVideoAI-$V-sin-notarizar.dmg" "required agreement"
run_case "sin perfil → aviso, sin notarizar"  one  missing  x        0 "BiruVideoAI-$V-sin-notarizar.dmg" "store-credentials"
run_case "dos certificados → firma por hash"  two  missing  x        0 "BiruVideoAI-$V-sin-notarizar.dmg" "Developer ID"     "codesign .*--sign $HASH_A"
echo "$FAILS fallo(s)"
exit $((FAILS > 0))
