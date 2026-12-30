#!/usr/bin/env bash
# Reproducibly build NeuTTS.xcframework (neuphonic/neutts v2.1.0) for InkBridge:
#   - Slices: macos (arm64), ios (arm64, 3 CPU tiers), ios-sim (arm64)
#   - Telemetry permanently compiled out (NEUTTS_TELEMETRY_DEFAULT=-1, NEUTTS_TELEMETRY_URL="")
#   - Japanese OpenJTalk/MeCab stripped (-DNEUTTS_JAPANESE=OFF)
#   - Syncs XCFramework, stock Chinese voices (lin/jun/wei), LICENSE & notices into Packages/NeuTTSRuntime/
#
# Usage:
#   tools/build_neutts_xcframework.sh [--slices "macos ios ios-sim"] [--skip-clone]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PACKAGE_DIR="$REPO_ROOT/Packages/NeuTTSRuntime"

NEUTTS_REPO="${NEUTTS_REPO:-https://github.com/neuphonic/neutts.git}"
NEUTTS_TAG="${NEUTTS_TAG:-v2.1.0}"
BUILD_SRC="${NEUTTS_BUILD_SRC:-/tmp/neutts-build-src}"
BUILD_OUT="${NEUTTS_BUILD_OUT:-/tmp/neutts-build-out}"
SLICES="macos ios ios-sim"
SKIP_CLONE=0
WITH_DSYM=0

while (($#)); do
    case "$1" in
        --slices) SLICES="$2"; shift 2 ;;
        --skip-clone) SKIP_CLONE=1; shift ;;
        --with-dsym) WITH_DSYM=1; shift ;;
        --src) BUILD_SRC="$2"; shift 2 ;;
        --out) BUILD_OUT="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "build_neutts_xcframework.sh: unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

# Ensure cmake and ninja are on PATH (supporting Homebrew, OpenHarmony SDK, Android SDK)
for candidate in \
    /opt/homebrew/bin \
    /usr/local/bin \
    "$HOME/Library/OpenHarmony/Sdk/23/native/build-tools/cmake/bin" \
    "$HOME/Library/Android/sdk/cmake/3.22.1/bin"
do
    if [[ -x "$candidate/cmake" ]] && ! command -v cmake >/dev/null 2>&1; then
        export PATH="$candidate:$PATH"
    fi
done

command -v cmake >/dev/null 2>&1 || {
    echo "build_neutts_xcframework.sh: cmake 3.20+ not found in PATH" >&2
    exit 1
}

if [[ "$SKIP_CLONE" == "0" ]]; then
    echo "== Cloning $NEUTTS_REPO ($NEUTTS_TAG) into $BUILD_SRC"
    rm -rf "$BUILD_SRC"
    git clone --branch "$NEUTTS_TAG" --depth 1 "$NEUTTS_REPO" "$BUILD_SRC"
elif [[ ! -d "$BUILD_SRC/runtime" ]]; then
    echo "build_neutts_xcframework.sh: --skip-clone set but $BUILD_SRC/runtime does not exist" >&2
    exit 1
fi

echo "== Patching build_apple.sh (-DNEUTTS_JAPANESE=OFF, optional dSYM) and telemetry-free PrivacyInfo.xcprivacy"
python3 - "$BUILD_SRC/runtime" "$WITH_DSYM" <<'PY'
import pathlib, plistlib, sys

rt = pathlib.Path(sys.argv[1])
with_dsym = sys.argv[2] == "1"

build_sh = rt / "scripts" / "build_apple.sh"
s = build_sh.read_text(encoding="utf-8")
needle = '-DNORMALISER_ICU_PREFIX="$ICU_WORK_DIR/$icu-trimmed" "$@"'
replacement = '-DNORMALISER_ICU_PREFIX="$ICU_WORK_DIR/$icu-trimmed" -DNEUTTS_JAPANESE="${NEUTTS_JAPANESE:-OFF}" "$@"'
if replacement not in s:
    if needle not in s:
        raise SystemExit("build_apple.sh configure line changed upstream")
    s = s.replace(needle, replacement, 1)

if not with_dsym:
    dsym_line = '    XCARGS+=(-framework "$dir/$NAME.framework" -debug-symbols "$bin.dSYM")'
    no_dsym_line = '    XCARGS+=(-framework "$dir/$NAME.framework")'
    if dsym_line in s:
        s = s.replace(dsym_line, no_dsym_line, 1)

build_sh.write_text(s, encoding="utf-8")

# Telemetry is compiled out completely; reflect that truthfully in PrivacyInfo.xcprivacy via plistlib (never regex on XML)
priv = rt / "apple" / "PrivacyInfo.xcprivacy"
with priv.open("rb") as f:
    plist_obj = plistlib.load(f)
plist_obj["NSPrivacyTracking"] = False
plist_obj["NSPrivacyTrackingDomains"] = []
plist_obj["NSPrivacyCollectedDataTypes"] = []
with priv.open("wb") as f:
    plistlib.dump(plist_obj, f, fmt=plistlib.FMT_XML, sort_keys=False)
PY

echo "== Building NeuTTS.xcframework (slices: $SLICES)"
rm -rf "$BUILD_OUT"
(
    cd "$BUILD_SRC/runtime"
    NEUTTS_JAPANESE=OFF \
    NEUTTS_TELEMETRY_DEFAULT=-1 \
    NEUTTS_TELEMETRY_URL="" \
    bash scripts/build_apple.sh --slices "$SLICES" --out "$BUILD_OUT"
)

echo "== Verifying telemetry string removal and required assets in every slice"
XC="$BUILD_OUT/NeuTTS.xcframework"
[[ -d "$XC" ]] || { echo "Missing $XC" >&2; exit 1; }

while IFS= read -r -d '' bin; do
    if strings "$bin" | grep -iE "supabase\.co|neutts-telemetry" >/dev/null 2>&1; then
        echo "ERROR: telemetry string leaked into $bin:" >&2
        strings "$bin" | grep -iE "supabase\.co|neutts-telemetry" >&2
        exit 1
    fi
    echo "   telemetry-clean: $bin ($(du -h "$bin" | cut -f1))"
done < <(find "$XC" -type f \( -path "*.framework/NeuTTS" -o -path "*.framework/Versions/A/NeuTTS" \) -print0)

for slice_dir in "$XC"/*/; do
    [[ -d "$slice_dir/NeuTTS.framework" ]] || continue
    fw="$slice_dir/NeuTTS.framework"
    if [[ -d "$fw/Versions/A/Resources/neutts-data" ]]; then
        data_dir="$fw/Versions/A/Resources/neutts-data"
        hdr="$fw/Versions/A/Headers/neutts.h"
        privacy="$fw/Versions/A/Resources/PrivacyInfo.xcprivacy"
    else
        data_dir="$fw/neutts-data"
        hdr="$fw/Headers/neutts.h"
        privacy="$fw/PrivacyInfo.xcprivacy"
    fi
    [[ -f "$data_dir/zh_g2p.bin" ]] || { echo "Missing zh_g2p.bin in $fw" >&2; exit 1; }
    [[ -f "$data_dir/base/acronyms.txt" ]] || { echo "Missing base/acronyms.txt in $fw" >&2; exit 1; }
    [[ -f "$hdr" ]] || { echo "Missing neutts.h in $fw" >&2; exit 1; }
    [[ -f "$privacy" ]] || { echo "Missing PrivacyInfo.xcprivacy in $fw" >&2; exit 1; }
    plutil -lint "$privacy" >/dev/null || { echo "Invalid PrivacyInfo.xcprivacy in $fw" >&2; exit 1; }
    echo "   slice-verified: $(basename "$slice_dir") (zh_g2p.bin + neutts.h + PrivacyInfo.xcprivacy OK)"
done

echo "== Installing artifacts into $PACKAGE_DIR"
mkdir -p "$PACKAGE_DIR/Frameworks" "$PACKAGE_DIR/Resources/Voices"
rm -rf "$PACKAGE_DIR/Frameworks/NeuTTS.xcframework"
cp -R "$XC" "$PACKAGE_DIR/Frameworks/NeuTTS.xcframework"

for voice in lin jun wei; do
    cp "$BUILD_SRC/neutts/voices/${voice}.mtv" "$PACKAGE_DIR/Resources/Voices/${voice}.mtv"
done

python3 - "$BUILD_SRC/neutts/voices/voices.json" "$PACKAGE_DIR/Resources/Voices/voices.json" <<'PY'
import json, sys
src = json.loads(open(sys.argv[1], encoding="utf-8").read())
subset = {k: src[k] for k in ("lin", "jun", "wei")}
open(sys.argv[2], "w", encoding="utf-8").write(json.dumps(subset, ensure_ascii=False, indent=2) + "\n")
PY

cp "$BUILD_SRC/runtime/LICENSE" "$PACKAGE_DIR/LICENSE"

echo "== Done! Installed NeuTTS.xcframework ($(du -sh "$PACKAGE_DIR/Frameworks/NeuTTS.xcframework" | cut -f1))"
