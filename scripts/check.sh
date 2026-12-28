#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "1. Checking shell script syntax..."
for f in "$REPO_ROOT/macos/setup.sh" "$REPO_ROOT/shared/ai/sync-skills.sh" "$REPO_ROOT/scripts/check.sh"; do
  bash -n "$f"
done

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck "$REPO_ROOT/macos/setup.sh" "$REPO_ROOT/shared/ai/sync-skills.sh" "$REPO_ROOT/scripts/check.sh"
fi

if command -v zsh >/dev/null 2>&1; then
  zsh -n "$REPO_ROOT/macos/zprofile"
  zsh -n "$REPO_ROOT/macos/zshrc"
fi

echo "2. Validating JSON manifests..."
for j in \
  "$REPO_ROOT/windows/winget-packages.json" \
  "$REPO_ROOT/shared/vscode/settings.json" \
  "$REPO_ROOT/shared/ai/mcp-servers.example.json"
do
  jq empty "$j"
done

echo "3. Checking for forbidden personal paths or secrets..."
if grep -rnE '(/Users/beyourahi|C:\\Users\\rahik|@gmail\.com|ghp_|gho_|sk-[A-Za-z0-9]{16,}|AKIA[0-9A-Z]{16})' \
  "$REPO_ROOT/macos" "$REPO_ROOT/windows" "$REPO_ROOT/shared" "$REPO_ROOT/README.md"
then
  echo "FAIL: Personal path or secret pattern detected." >&2
  exit 1
fi

if command -v gitleaks >/dev/null 2>&1; then
  gitleaks detect --no-git --source "$REPO_ROOT" --exit-code 1
fi

echo "PASS: All syntax, JSON, privacy, and secret checks passed."
