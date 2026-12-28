#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILLS_FILE="$SCRIPT_DIR/skills.txt"

if ! command -v bunx >/dev/null 2>&1; then
  echo "sync-skills: bunx is required (install Bun first)." >&2
  exit 1
fi

while IFS= read -r repo; do
  repo="${repo%%#*}"
  repo="${repo#"${repo%%[![:space:]]*}"}"
  repo="${repo%"${repo##*[![:space:]]}"}"
  [ -z "$repo" ] && continue
  echo "Syncing skills from $repo..."
  bunx skills add "$repo" --all -g -y
done < "$SKILLS_FILE"

echo "Skill sync complete."
