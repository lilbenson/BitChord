#!/usr/bin/env python3
"""Cancel the previous unfinished Codemagic build (if any) and start a new BitChord custom IPA build."""

from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

APP_ID = "6b1d87fc2af845e8542eda2c"
WORKFLOW_ID = "build-custom-ipa"
BRANCH = "custom-ui-1.3.4"
API_BASE = "https://api.codemagic.io"

REPO_ROOT = Path(__file__).resolve().parent.parent
ENV_FILE = REPO_ROOT / ".env"
LAST_BUILD_FILE = REPO_ROOT / ".cm_last_build"


def load_api_token() -> str:
    token = os.environ.get("CM_API_TOKEN", "").strip()
    if token:
        return token
    if ENV_FILE.exists():
        for raw_line in ENV_FILE.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            if key.strip() == "CM_API_TOKEN":
                cleaned = value.strip().strip('"').strip("'")
                if cleaned:
                    return cleaned
    raise SystemExit(f"ERROR: CM_API_TOKEN not found in environment or {ENV_FILE}")


def api_post(path: str, token: str, payload: dict | None = None) -> tuple[int, str]:
    url = f"{API_BASE}{path}"
    data = json.dumps(payload).encode("utf-8") if payload is not None else b""
    headers = {
        "x-auth-token": token,
        "Accept": "application/json",
        "User-Agent": "BitChord-Codemagic-Trigger/1.0",
    }
    if payload is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status, resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as err:
        body = err.read().decode("utf-8", errors="replace")
        return err.code, body


def cancel_previous_build(token: str) -> None:
    if not LAST_BUILD_FILE.exists():
        return
    old_build_id = LAST_BUILD_FILE.read_text(encoding="utf-8").strip()
    if not old_build_id:
        return
    print(f"Checking previous Codemagic build {old_build_id}...")
    status, body = api_post(f"/api/v3/builds/{old_build_id}/cancel", token)
    if status == 404:
        # Fallback to v1 endpoint if v3 returns 404.
        status, body = api_post(f"/builds/{old_build_id}/cancel", token)
    if 200 <= status < 300:
        print(f"Cancelled previous unfinished build: {old_build_id}")
    elif status in (409, 404):
        print(f"Previous build {old_build_id} already finished or not cancellable (HTTP {status}); ignoring.")
    else:
        print(f"Warning: cancel for {old_build_id} returned HTTP {status}: {body}", file=sys.stderr)


def start_new_build(token: str) -> str:
    payload = {
        "workflowId": WORKFLOW_ID,
        "branch": BRANCH,
    }
    status, body = api_post(f"/api/v3/apps/{APP_ID}/builds", token, payload)
    if status == 404:
        # Fallback to Codemagic REST v1 endpoint if v3 is unavailable.
        v1_payload = {
            "appId": APP_ID,
            "workflowId": WORKFLOW_ID,
            "branch": BRANCH,
        }
        status, body = api_post("/builds", token, v1_payload)

    if not (200 <= status < 300):
        raise SystemExit(f"ERROR: Failed to trigger Codemagic build (HTTP {status}): {body}")

    try:
        parsed = json.loads(body) if body.strip() else {}
    except json.JSONDecodeError:
        parsed = {}

    build_id = (
        parsed.get("buildId")
        or parsed.get("_id")
        or parsed.get("id")
        or (parsed.get("build") or {}).get("_id")
        or (parsed.get("build") or {}).get("id")
        or ""
    )
    if not build_id:
        raise SystemExit(f"ERROR: Codemagic returned HTTP {status} without buildId: {body}")
    return str(build_id)


def main() -> None:
    token = load_api_token()
    cancel_previous_build(token)
    build_id = start_new_build(token)
    LAST_BUILD_FILE.write_text(build_id + "\n", encoding="utf-8")
    build_url = f"https://codemagic.io/app/{APP_ID}/build/{build_id}"
    print(f"Started Codemagic build: {build_id}")
    print(f"Workflow: {WORKFLOW_ID} | Branch: {BRANCH}")
    print(f"Build URL: {build_url}")


if __name__ == "__main__":
    main()
