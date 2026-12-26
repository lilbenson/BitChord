#!/bin/zsh
# Custom build based on the 1.0.2 UI (commit 390b058, "BitChord for iOS 1.0.2 (build 9)"),
# with the custom changes in custom-overlay/ applied on top.
#
# This branch carries the newer source tree plus the Build IPA workflow; the workflow runs
# this script, which checks out the 1.0.2 base from this same (public) repository, overlays
# the custom files, automatically increments the patch MARKETING_VERSION (e.g. 1.3.8 -> 1.3.9
# -> 1.3.10) and CURRENT_PROJECT_VERSION from custom-source.json so SideStore always detects
# an update, and then runs the 1.0.2 tree's own scripts/make-ipa.sh. No secrets are used:
# the IPA is ad-hoc signed and the sideloader re-signs with the installer's own Apple ID.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

BASE_SHA="390b05884987c018b2efffaef535a92d9f3d9999"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Checking out 1.0.2 base $BASE_SHA"
git clone --quiet --filter=blob:none "https://github.com/lilbenson/BitChord.git" "$WORK/base"
git -C "$WORK/base" checkout --quiet "$BASE_SHA"

echo "Applying custom overlay"
cp -R "$ROOT/custom-overlay/." "$WORK/base/"

# Auto-increment patch MARKETING_VERSION (1.3.8 -> 1.3.9 -> 1.3.10) and build number
# from custom-source.json (with floor 1.3.81 / 101), or honour explicit CUSTOM_VERSION / CUSTOM_BUILD.
read -r NEXT_VERSION NEXT_BUILD <<< "$(python3 - "$ROOT/custom-source.json" <<'PY'
import json, os, sys

# The last handoff test IPA was 1.3.80 (100), ahead of the published feed.
floor_ver = (1, 3, 81)
floor_build = 101

cur_ver = (1, 3, 8)
cur_build = 28

src_path = sys.argv[1]
if os.path.exists(src_path):
    with open(src_path, "r", encoding="utf-8") as f:
        data = json.load(f)
    apps = data.get("apps") or []
    if apps:
        app = apps[0]
        latest = (app.get("versions") or [{}])[0]
        v_str = str(latest.get("version") or app.get("version") or "1.3.8")
        parts = [int(p) for p in v_str.split(".") if p.isdigit()]
        if len(parts) >= 3:
            cur_ver = (parts[0], parts[1], parts[2])
        elif len(parts) == 2:
            cur_ver = (parts[0], parts[1], 0)
        b_str = str(latest.get("buildVersion") or "28")
        if b_str.isdigit():
            cur_build = int(b_str)

next_ver_tuple = max((cur_ver[0], cur_ver[1], cur_ver[2] + 1), floor_ver)
next_ver = os.environ.get("CUSTOM_VERSION") or f"{next_ver_tuple[0]}.{next_ver_tuple[1]}.{next_ver_tuple[2]}"
next_build = os.environ.get("CUSTOM_BUILD") or str(max(cur_build + 1, floor_build))
print(f"{next_ver} {next_build}")
PY
)"

echo "Bumping version 1.0.2 (9) -> ${NEXT_VERSION} (${NEXT_BUILD})"
sed -i '' \
  -e "s/MARKETING_VERSION = 1\.0\.2;/MARKETING_VERSION = ${NEXT_VERSION};/g" \
  -e "s/CURRENT_PROJECT_VERSION = 9;/CURRENT_PROJECT_VERSION = ${NEXT_BUILD};/g" \
  "$WORK/base/App/BitChord.xcodeproj/project.pbxproj"
grep -m2 -E 'MARKETING_VERSION|CURRENT_PROJECT_VERSION' \
  "$WORK/base/App/BitChord.xcodeproj/project.pbxproj"

chmod +x "$WORK/base/scripts/"*.sh

# The 1.0.2 sources use Swift 6.2 syntax (nonisolated(nonsending)), so build with the
# newest Xcode installed on the runner even if the workflow picked an older default.
# Written in bash + zsh compatible syntax so both `bash` (Codemagic) and `zsh` (GitHub Actions) work.
newest_xcode="$(ls -1d /Applications/Xcode_*.app /Applications/Xcode-*.app 2>/dev/null | sort -Vr | head -n 1 || true)"
if [[ -n "$newest_xcode" && -d "$newest_xcode/Contents/Developer" ]]; then
  export DEVELOPER_DIR="$newest_xcode/Contents/Developer"
fi
echo "::notice::Xcode candidates: $(ls -d /Applications/Xcode*.app 2>/dev/null | tr '\n' ' ')"
echo "::notice::Using DEVELOPER_DIR=${DEVELOPER_DIR:-default} $(xcodebuild -version 2>/dev/null | head -n 1)"
cd "$WORK/base"
if ! scripts/make-ipa.sh > "$WORK/build.log" 2>&1; then
  echo "Build failed; last log lines:"
  tail -n 100 "$WORK/build.log"
  grep -E "error:|BUILD FAILED|fatal" "$WORK/build.log" | tail -n 30 | while IFS= read -r line; do
    esc=$(printf '%s' "$line" | sed 's/%/%25/g')
    echo "::error::$esc"
  done
  exit 1
fi
tail -n 20 "$WORK/build.log"

mkdir -p "$ROOT/build"
find "$ROOT/build" -maxdepth 1 -name '*.ipa' -delete
cp build/*.ipa "$ROOT/build/"
ls -lh "$ROOT/build/"
