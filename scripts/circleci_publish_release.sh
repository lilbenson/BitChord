#!/usr/bin/env bash
set -euo pipefail

TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-${GITHUB_PAT:-}}}"
if [[ -z "$TOKEN" ]]; then
  echo "ERROR: Missing GitHub token in CircleCI environment variables (expected GH_TOKEN, GITHUB_TOKEN, or GITHUB_PAT)." >&2
  exit 1
fi

REPO="lilbenson/BitChord"
RELEASE_TAG="custom-ui-1.3.4"
BRANCH="custom-ui-1.3.4"

IPA_PATH=$(ls -1 build/*.ipa | head -n 1)
IPA_NAME=$(basename "$IPA_PATH")
IPA_SIZE=$(stat -f%z "$IPA_PATH")
DOWNLOAD_URL="https://github.com/${REPO}/releases/download/${RELEASE_TAG}/${IPA_NAME}"
RELEASE_DATE=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

TMP_PLIST=$(mktemp)
unzip -p "$IPA_PATH" "Payload/BitChord.app/Info.plist" > "$TMP_PLIST"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$TMP_PLIST")
BUILD_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$TMP_PLIST")
rm -f "$TMP_PLIST"

echo "Publishing ${IPA_NAME} (${VERSION} / build ${BUILD_VERSION}, ${IPA_SIZE} bytes) to release ${RELEASE_TAG}..."
if command -v gh >/dev/null 2>&1; then
  export GH_TOKEN="$TOKEN"
  if gh release view "$RELEASE_TAG" --repo "$REPO" >/dev/null 2>&1; then
    gh release upload "$RELEASE_TAG" "$IPA_PATH" --repo "$REPO" --clobber
  else
    gh release create "$RELEASE_TAG" "$IPA_PATH" --repo "$REPO" \
      --title "BitChord 1.3.4 custom UI" \
      --notes "Unsigned IPA for sideloading via SideStore / AltStore. Re-sign with your own Apple ID."
  fi
else
  export TOKEN REPO RELEASE_TAG IPA_PATH IPA_NAME
  python3 - <<'PY'
import json, os, urllib.error, urllib.parse, urllib.request

token = os.environ["TOKEN"]
repo = os.environ["REPO"]
tag = os.environ["RELEASE_TAG"]
ipa_path = os.environ["IPA_PATH"]
ipa_name = os.environ["IPA_NAME"]

api_headers = {
    "Authorization": f"Bearer {token}",
    "Accept": "application/vnd.github+json",
    "X-GitHub-Api-Version": "2022-11-28",
    "User-Agent": "CircleCI-BitChord-Release",
}

def api_req(method, url, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    headers = dict(api_headers)
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req) as resp:
        raw = resp.read()
        return json.loads(raw.decode("utf-8")) if raw else None

try:
    release = api_req("GET", f"https://api.github.com/repos/{repo}/releases/tags/{tag}")
except urllib.error.HTTPError as e:
    if e.code != 404:
        raise
    release = api_req("POST", f"https://api.github.com/repos/{repo}/releases", {
        "tag_name": tag,
        "target_commitish": tag,
        "name": "BitChord 1.3.4 custom UI",
        "body": "Unsigned IPA for sideloading via SideStore / AltStore. Re-sign with your own Apple ID.",
    })

release_id = release["id"]
for asset in release.get("assets", []):
    if asset.get("name") == ipa_name:
        api_req("DELETE", f"https://api.github.com/repos/{repo}/releases/assets/{asset['id']}")

upload_url = f"https://uploads.github.com/repos/{repo}/releases/{release_id}/assets?name={urllib.parse.quote(ipa_name)}"
with open(ipa_path, "rb") as f:
    ipa_bytes = f.read()
upload_headers = dict(api_headers)
upload_headers["Content-Type"] = "application/octet-stream"
upload_headers["Content-Length"] = str(len(ipa_bytes))
req = urllib.request.Request(upload_url, data=ipa_bytes, headers=upload_headers, method="POST")
with urllib.request.urlopen(req) as resp:
    print("Uploaded release asset:", resp.status)
PY
fi

# Sync explicitly with the branch ref (never the tag of the same name) before editing custom-source.json.
AUTH_URL="https://x-access-token:${TOKEN}@github.com/${REPO}.git"
git remote set-url origin "$AUTH_URL"
git fetch origin "refs/heads/${BRANCH}:refs/remotes/origin/${BRANCH}"
git reset --hard "refs/remotes/origin/${BRANCH}"

export VERSION BUILD_VERSION IPA_SIZE DOWNLOAD_URL RELEASE_DATE
export MIN_OS_VERSION="17.0"
python3 scripts/update_custom_source.py

git config user.name "circleci-bot"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add custom-source.json CHANGELOG.md
if ! git diff --cached --quiet; then
  git commit -m "Update custom-source.json and CHANGELOG.md [skip ci]"
  git push origin "HEAD:refs/heads/${BRANCH}"
fi
