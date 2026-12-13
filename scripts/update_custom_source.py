#!/usr/bin/env python3
"""Update custom-source.json (preserving full SideStore Version History) and archive CHANGELOG.md."""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

SOURCE_PATH = Path("custom-source.json")
CHANGELOG_PATH = Path("CHANGELOG.md")

SKIP_CI_RE = re.compile(r"\s*\[(?:skip ci|ci skip)\]\s*", re.IGNORECASE)
UNRELEASED_HEADER_RE = re.compile(r"^##\s+\[Unreleased\]\s*$", re.MULTILINE)
VERSION_HEADER_RE = re.compile(r"^##\s+\[(.+?)\].*$", re.MULTILINE)


def clean_commit_subject(subject: str) -> str:
    cleaned = SKIP_CI_RE.sub(" ", subject).strip()
    return re.sub(r"\s{2,}", " ", cleaned)


def extract_and_archive_changelog(version: str, iso_date: str) -> str | None:
    if not CHANGELOG_PATH.exists():
        return None

    text = CHANGELOG_PATH.read_text(encoding="utf-8").replace("\r\n", "\n")
    m = UNRELEASED_HEADER_RE.search(text)
    if not m:
        return None

    body_start = m.end()
    next_header = VERSION_HEADER_RE.search(text, body_start)
    body_end = next_header.start() if next_header else len(text)
    raw_body = text[body_start:body_end]

    lines = [
        line.rstrip()
        for line in raw_body.splitlines()
        if line.strip() and not line.strip().startswith("<!--")
    ]
    notes = "\n".join(lines).strip()
    if not notes:
        return None

    short_date = iso_date[:10]
    rest = text[body_end:].lstrip("\n")

    # Replace existing section for this exact version if re-building the same version,
    # otherwise prepend the archived section right beneath `## [Unreleased]`.
    same_ver_re = re.compile(
        rf"^##\s+\[{re.escape(version)}\][^\n]*\n.*?(?=^##\s+\[|\Z)",
        re.MULTILINE | re.DOTALL,
    )
    archived_block = f"## [{version}] - {short_date}\n{notes}\n\n"
    if same_ver_re.search(rest):
        rest = same_ver_re.sub(archived_block, rest, count=1)
    else:
        rest = archived_block + rest

    prefix = text[: m.start()]
    updated = f"{prefix}## [Unreleased]\n\n{rest}".rstrip() + "\n"
    CHANGELOG_PATH.write_text(updated, encoding="utf-8")
    return notes


def fallback_notes_from_git(version: str, build_version: str) -> str:
    # Collect commits since the previous bot source update (or fallback to the latest 10 commits).
    try:
        prev_bot = subprocess.check_output(
            [
                "git",
                "log",
                "--grep=Update custom-source.json",
                "-n",
                "1",
                "--pretty=%H",
            ],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        rev_range = f"{prev_bot}..HEAD" if prev_bot else "-n 10"
        cmd = ["git", "log", "--pretty=%s"]
        if prev_bot:
            cmd.append(rev_range)
        else:
            cmd.extend(["-n", "10"])
        raw_commits = subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL).splitlines()
    except Exception:
        raw_commits = []

    bullets: list[str] = []
    for subj in raw_commits:
        cleaned = clean_commit_subject(subj)
        if not cleaned or cleaned.lower().startswith("update custom-source.json"):
            continue
        bullets.append(f"- {cleaned}")

    if bullets:
        return "\n".join(bullets)
    return f"- 例行穩定性與效能優化（v{version} Build {build_version}）"


def main() -> int:
    version = os.environ["VERSION"].strip()
    build_version = str(os.environ["BUILD_VERSION"]).strip()
    size = int(os.environ["IPA_SIZE"])
    download_url = os.environ["DOWNLOAD_URL"].strip()
    date = os.environ["RELEASE_DATE"].strip()
    min_os = os.environ.get("MIN_OS_VERSION", "17.0").strip() or "17.0"

    notes = extract_and_archive_changelog(version, date)
    if not notes:
        notes = fallback_notes_from_git(version, build_version)

    with SOURCE_PATH.open("r", encoding="utf-8") as f:
        data = json.load(f)

    app = data["apps"][0]
    app["version"] = version
    app["versionDate"] = date
    app["versionDescription"] = notes
    app["downloadURL"] = download_url
    app["size"] = size

    entry = {
        "version": version,
        "buildVersion": build_version,
        "date": date,
        "localizedDescription": notes,
        "downloadURL": download_url,
        "size": size,
        "minOSVersion": min_os,
    }

    existing_versions = [
        v for v in app.get("versions", []) if isinstance(v, dict) and int(v.get("size", 0)) > 0
    ]

    # Update in place if this exact (version, buildVersion) already exists; otherwise insert at index 0
    # and keep the complete historical version list intact for SideStore Version History.
    updated_versions: list[dict] = []
    replaced = False
    for item in existing_versions:
        if item.get("version") == version and str(item.get("buildVersion", "")) == build_version:
            if not replaced:
                updated_versions.append(entry)
                replaced = True
        else:
            updated_versions.append(item)

    if not replaced:
        updated_versions.insert(0, entry)

    app["versions"] = updated_versions

    with SOURCE_PATH.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")

    print(f"Updated {SOURCE_PATH} with v{version} ({build_version}); total versions: {len(updated_versions)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
