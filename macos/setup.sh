#!/usr/bin/env bash
set -euo pipefail

# Thin backward-compatible wrapper forwarding to the unified bootstrap.sh.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec "$REPO_ROOT/bootstrap.sh" "$@"
