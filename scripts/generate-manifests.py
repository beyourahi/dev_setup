#!/usr/bin/env python3
"""Generate or validate derived OS manifests from manifest/packages.json."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
MANIFEST_PATH = REPO_ROOT / "manifest" / "packages.json"
BREWFILE_PATH = REPO_ROOT / "macos" / "Brewfile"
WINGET_PATH = REPO_ROOT / "windows" / "winget-packages.json"

PROFILE_LABELS = {
    "core": "Core CLI",
    "dev": "Dev runtimes & utilities",
    "ai": "AI harnesses",
    "cloud": "Cloud CLIs",
    "desktop": "Desktop apps & fonts",
}


def load_manifest() -> dict:
    with MANIFEST_PATH.open("r", encoding="utf-8") as fh:
        return json.load(fh)


def render_brewfile(manifest: dict) -> str:
    lines: list[str] = [
        "# Generated from manifest/packages.json by scripts/generate-manifests.py",
        "# Do not edit manually; update manifest/packages.json and re-run the generator.",
        "",
    ]

    taps = manifest.get("homebrew_taps", [])
    if taps:
        for tap in taps:
            lines.append(f'tap "{tap}"')
        lines.append("")

    seen_brews: set[str] = set()
    seen_casks: set[str] = set()

    for profile in ("core", "dev", "ai", "cloud", "desktop"):
        brews: list[str] = []
        casks: list[str] = []
        for pkg in manifest.get("packages", []):
            if "macos" not in pkg.get("os", ["macos", "linux", "windows"]):
                continue
            if profile not in pkg.get("profiles", []):
                continue
            brew_name = pkg.get("brew")
            if isinstance(brew_name, str) and brew_name and brew_name not in seen_brews:
                seen_brews.add(brew_name)
                brews.append(brew_name)
            cask_name = pkg.get("brew_cask")
            if isinstance(cask_name, str) and cask_name and cask_name not in seen_casks:
                seen_casks.add(cask_name)
                casks.append(cask_name)

        if not brews and not casks:
            continue

        lines.append(f"# {PROFILE_LABELS.get(profile, profile)}")
        for item in brews:
            lines.append(f'brew "{item}"')
        for item in casks:
            lines.append(f'cask "{item}"')
        lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def render_winget(manifest: dict) -> str:
    seen_ids: set[str] = set()
    packages: list[dict[str, str]] = []

    for pkg in manifest.get("packages", []):
        if "windows" not in pkg.get("os", ["macos", "linux", "windows"]):
            continue
        winget_id = pkg.get("winget")
        if isinstance(winget_id, str) and winget_id and winget_id not in seen_ids:
            seen_ids.add(winget_id)
            packages.append({"PackageIdentifier": winget_id})

    payload = {
        "$schema": "https://aka.ms/winget-packages.schema.2.0.json",
        "Sources": [
            {
                "SourceDetails": manifest["winget_source"],
                "Packages": packages,
            }
        ],
    }
    return json.dumps(payload, indent=2) + "\n"


def sync_file(path: Path, expected: str, check_only: bool) -> bool:
    current = path.read_text(encoding="utf-8") if path.exists() else None
    if current == expected:
        return True
    if check_only:
        print(f"DRIFT: {path.relative_to(REPO_ROOT)} is out of sync with manifest/packages.json", file=sys.stderr)
        return False
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(expected, encoding="utf-8", newline="\n")
    print(f"UPDATED: {path.relative_to(REPO_ROOT)}")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or check OS package manifests.")
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify generated files match manifest/packages.json without writing.",
    )
    args = parser.parse_args()

    manifest = load_manifest()
    ok = True
    ok &= sync_file(BREWFILE_PATH, render_brewfile(manifest), args.check)
    ok &= sync_file(WINGET_PATH, render_winget(manifest), args.check)

    if not ok:
        print("Run `python3 scripts/generate-manifests.py` to regenerate manifests.", file=sys.stderr)
        return 1
    if args.check:
        print("PASS: Derived manifests match manifest/packages.json.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
