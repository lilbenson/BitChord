#!/bin/zsh
# Custom build based on the 1.0.2 UI (commit 390b058, "BitChord for iOS 1.0.2 (build 9)"),
# with the custom changes in custom-overlay/ applied on top.
#
# This branch carries the newer source tree plus the Build IPA workflow; the workflow runs
# this script, which checks out the 1.0.2 base from this same (public) repository, overlays
# the custom files, bumps the version to 1.3.8 (27) so it installs over the previous custom build,
# and then runs the 1.0.2 tree's own scripts/make-ipa.sh. No secrets are used: the IPA is
# ad-hoc signed and the sideloader re-signs with the installer's own Apple ID.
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

echo "Bumping version 1.0.2 (9) -> 1.3.8 (27)"
sed -i '' \
  -e 's/MARKETING_VERSION = 1\.0\.2;/MARKETING_VERSION = 1.3.8;/g' \
  -e 's/CURRENT_PROJECT_VERSION = 9;/CURRENT_PROJECT_VERSION = 27;/g' \
  "$WORK/base/App/BitChord.xcodeproj/project.pbxproj"
grep -m2 -E 'MARKETING_VERSION|CURRENT_PROJECT_VERSION' \
  "$WORK/base/App/BitChord.xcodeproj/project.pbxproj"

chmod +x "$WORK/base/scripts/"*.sh

# The 1.0.2 sources use Swift 6.2 syntax (nonisolated(nonsending)), so build with the
# newest Xcode installed on the runner even if the workflow picked an older default.
for candidate in /Applications/Xcode_*.app(On); do
  if [[ -d "$candidate/Contents/Developer" ]]; then
    export DEVELOPER_DIR="$candidate/Contents/Developer"
    break
  fi
done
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
cp build/*.ipa "$ROOT/build/"
ls -lh "$ROOT/build/"
