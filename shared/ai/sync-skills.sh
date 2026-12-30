#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILLS_FILE="$SCRIPT_DIR/skills.txt"
LOCAL_SKILLS_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/dev_setup/skills.local.txt"

SCOPE="all"
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: sync-skills.sh [--core-only | --all] [--dry-run]
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --core-only) SCOPE="core" ;;
    --all) SCOPE="all" ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "sync-skills: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ "$DRY_RUN" -eq 0 ] && ! command -v bunx >/dev/null 2>&1; then
  echo "sync-skills: bunx is required (install Bun first)." >&2
  exit 1
fi

sync_file() {
  local file="$1"
  local section="core"
  [ -f "$file" ] || return 0

  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -z "$line" ] && continue

    case "$line" in
      "[core]") section="core"; continue ;;
      "[optional]") section="optional"; continue ;;
    esac

    if [ "$SCOPE" = "core" ] && [ "$section" != "core" ]; then
      continue
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
      echo "[dry-run] bunx skills add $line --all -g -y"
    else
      echo "Syncing skills from $line..."
      bunx skills add "$line" --all -g -y
    fi
  done < "$file"
}

sync_file "$SKILLS_FILE"
sync_file "$LOCAL_SKILLS_FILE"

echo "Skill sync complete."
