#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=lib/common.sh
. "$REPO_ROOT/lib/common.sh"
# shellcheck source=lib/link.sh
. "$REPO_ROOT/lib/link.sh"

PROFILE_ARG=""
NO_GUI=0
JSON_MODE=0

usage() {
  cat <<'EOF'
Usage: doctor.sh [--profile <csv>] [--no-gui] [--json]
Audits installed tools vs manifest, PATH order, link integrity, and auth readiness.
Never reads or prints secrets.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --profile)
      [ "$#" -ge 2 ] || { log_err "--profile requires a value"; exit 2; }
      PROFILE_ARG="$2"
      shift
      ;;
    --profile=*)
      PROFILE_ARG="${1#--profile=}"
      ;;
    --no-gui)
      NO_GUI=1
      ;;
    --json)
      JSON_MODE=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      log_err "Unknown option: $1"
      usage >&2
      exit 2
      ;;
  esac
  shift
done

export NO_GUI

TARGET_OS="$(detect_os)"
TARGET_ARCH="$(detect_arch)"
ACTIVE_PROFILES="$(resolve_profiles "$PROFILE_ARG" "$TARGET_OS" "$NO_GUI")"

# Capture caller PATH before augmenting so PATH auditing reflects the real shell environment.
CALLER_PATH="$PATH"
if [ "${DEV_SETUP_DOCTOR_RAW_PATH:-0}" -ne 1 ]; then
  ensure_user_paths
fi

REQ_OK=0
REQ_MISSING=0
OPT_OK=0
OPT_MISSING=0
LINKS_OK=0
LINKS_BROKEN=0
LINKS_SKIPPED=0

TOOL_ROWS=""
LINK_ROWS=""
PATH_ROWS=""
AUTH_ROWS=""

# 1. Audit packages
pkg_rows="$(manifest_query_packages "$REPO_ROOT/manifest/packages.json" "$TARGET_OS" "$ACTIVE_PROFILES")"
while IFS=$'\t' read -r id check_cmd optional _b _bc _a _d _p _z _k _bg _ng _inst; do
  [ -z "$id" ] && continue
  if [ "$check_cmd" = "-" ]; then
    continue
  fi
  if command -v "$check_cmd" >/dev/null 2>&1; then
    if [ "$optional" = "true" ]; then
      OPT_OK=$((OPT_OK + 1))
      status="ok"
    else
      REQ_OK=$((REQ_OK + 1))
      status="ok"
    fi
  else
    if [ "$optional" = "true" ]; then
      OPT_MISSING=$((OPT_MISSING + 1))
      status="optional_missing"
    else
      REQ_MISSING=$((REQ_MISSING + 1))
      status="missing"
    fi
  fi
  TOOL_ROWS="${TOOL_ROWS}${id}	${check_cmd}	${optional}	${status}
"
done <<< "$pkg_rows"

# 2. Audit caller PATH presence and precedence relative to /usr/bin
path_index_of() {
  local path_str="$1"
  local target="$2"
  local idx=0
  local entry
  local old_ifs="$IFS"
  IFS=':'
  for entry in $path_str; do
    IFS="$old_ifs"
    if [ "$entry" = "$target" ]; then
      printf '%d\n' "$idx"
      return 0
    fi
    idx=$((idx + 1))
  done
  IFS="$old_ifs"
  printf '%d\n' "-1"
}

USR_BIN_IDX="$(path_index_of "$CALLER_PATH" "/usr/bin")"

check_path_dir() {
  local dir="$1"
  local on_path="false"
  local before_usr_bin="false"
  local exists="false"
  local dir_idx
  [ -d "$dir" ] && exists="true"
  dir_idx="$(path_index_of "$CALLER_PATH" "$dir")"
  if [ "$dir_idx" -ge 0 ]; then
    on_path="true"
    if [ "$USR_BIN_IDX" -lt 0 ] || [ "$dir_idx" -lt "$USR_BIN_IDX" ]; then
      before_usr_bin="true"
    fi
  fi
  PATH_ROWS="${PATH_ROWS}${dir}	${exists}	${on_path}	${before_usr_bin}
"
}

check_path_dir "$HOME/.local/bin"
check_path_dir "$HOME/.agents/bin"
check_path_dir "$HOME/.bun/bin"
check_path_dir "$HOME/.cargo/bin"
if [ "$TARGET_OS" = "macos" ]; then
  if [ -d /opt/homebrew/bin ]; then
    check_path_dir "/opt/homebrew/bin"
  elif [ -d /usr/local/bin ]; then
    check_path_dir "/usr/local/bin"
  fi
fi

# 3. Audit declarative links
link_rows="$(manifest_query_links "$REPO_ROOT/manifest/links.json" "$TARGET_OS")"
while IFS=$'\t' read -r id src_rel dest_raw mode gui; do
  [ -z "$id" ] && continue
  if [ "$gui" = "true" ] && [ "$NO_GUI" -eq 1 ]; then
    LINKS_SKIPPED=$((LINKS_SKIPPED + 1))
    LINK_ROWS="${LINK_ROWS}${id}	${dest_raw}	${mode}	skipped
"
    continue
  fi
  src_abs="$REPO_ROOT/$src_rel"
  dest="$(expand_link_dest "$dest_raw")"
  status="missing"
  case "$mode" in
    symlink)
      if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$src_abs" ]; then
        status="ok"
        LINKS_OK=$((LINKS_OK + 1))
      elif [ -e "$dest" ] || [ -L "$dest" ]; then
        status="drift"
        LINKS_BROKEN=$((LINKS_BROKEN + 1))
      else
        status="missing"
        LINKS_BROKEN=$((LINKS_BROKEN + 1))
      fi
      ;;
    template-if-missing)
      if [ -e "$dest" ] || [ -L "$dest" ]; then
        status="ok"
        LINKS_OK=$((LINKS_OK + 1))
      else
        status="missing"
        LINKS_BROKEN=$((LINKS_BROKEN + 1))
      fi
      ;;
  esac
  LINK_ROWS="${LINK_ROWS}${id}	${dest_raw}	${mode}	${status}
"
done <<< "$link_rows"

# 4. Audit auth readiness (boolean/status only; never reads or prints secret values)
git_auth="unconfigured"
if command -v git >/dev/null 2>&1; then
  g_name="$(git config --get user.name 2>/dev/null || true)"
  g_email="$(git config --get user.email 2>/dev/null || true)"
  if [ -n "$g_name" ] && [ -n "$g_email" ] && [ "$g_name" != "YOUR_NAME" ] && [ "$g_email" != "YOUR_EMAIL" ]; then
    git_auth="ready"
  fi
fi
AUTH_ROWS="${AUTH_ROWS}git-identity	${git_auth}
"

gh_auth="not_installed"
if command -v gh >/dev/null 2>&1; then
  if gh auth status >/dev/null 2>&1; then
    gh_auth="ready"
  else
    gh_auth="unauthenticated"
  fi
fi
AUTH_ROWS="${AUTH_ROWS}gh	${gh_auth}
"

cf_auth="unauthenticated"
if [ -n "${CLOUDFLARE_API_TOKEN:-}" ] || [ -d "$HOME/.config/.wrangler" ] || [ -d "$HOME/Library/Preferences/.wrangler" ] || [ -d "$HOME/.config/cf" ]; then
  cf_auth="ready"
elif ! command -v cf >/dev/null 2>&1 && ! command -v wrangler >/dev/null 2>&1; then
  cf_auth="not_installed"
fi
AUTH_ROWS="${AUTH_ROWS}cloudflare	${cf_auth}
"

claude_auth="not_installed"
if command -v claude >/dev/null 2>&1; then
  if [ -d "$HOME/.claude" ]; then
    claude_auth="configured"
  else
    claude_auth="unauthenticated"
  fi
fi
AUTH_ROWS="${AUTH_ROWS}claude	${claude_auth}
"

opencode_auth="not_installed"
if command -v opencode >/dev/null 2>&1; then
  if [ -d "$HOME/.config/opencode" ] || [ -d "$HOME/.local/share/opencode" ]; then
    opencode_auth="configured"
  else
    opencode_auth="unauthenticated"
  fi
fi
AUTH_ROWS="${AUTH_ROWS}opencode	${opencode_auth}
"

OVERALL_OK="true"
EXIT_CODE=0
if [ "$REQ_MISSING" -gt 0 ] || [ "$LINKS_BROKEN" -gt 0 ]; then
  OVERALL_OK="false"
  EXIT_CODE=1
fi

if [ "$JSON_MODE" -eq 1 ]; then
  if command -v jq >/dev/null 2>&1; then
    jq -n \
      --arg os "$TARGET_OS" \
      --arg arch "$TARGET_ARCH" \
      --arg profiles "$ACTIVE_PROFILES" \
      --argjson ok "$OVERALL_OK" \
      --argjson req_ok "$REQ_OK" \
      --argjson req_missing "$REQ_MISSING" \
      --argjson opt_ok "$OPT_OK" \
      --argjson opt_missing "$OPT_MISSING" \
      --argjson links_ok "$LINKS_OK" \
      --argjson links_broken "$LINKS_BROKEN" \
      --argjson links_skipped "$LINKS_SKIPPED" \
      --arg tool_rows "$TOOL_ROWS" \
      --arg path_rows "$PATH_ROWS" \
      --arg link_rows "$LINK_ROWS" \
      --arg auth_rows "$AUTH_ROWS" '
      def parse_tsv($s; $keys):
        [($s | split("\n")[]) | select(length > 0) | split("\t") as $c |
          reduce range(0; $keys | length) as $i ({}; .[$keys[$i]] = $c[$i])];
      {
        os: $os,
        arch: $arch,
        profiles: ($profiles | split(",")),
        ok: $ok,
        summary: {
          required_ok: $req_ok,
          required_missing: $req_missing,
          optional_ok: $opt_ok,
          optional_missing: $opt_missing,
          links_ok: $links_ok,
          links_broken: $links_broken,
          links_skipped: $links_skipped
        },
        tools: parse_tsv($tool_rows; ["id", "cmd", "optional", "status"]),
        path: parse_tsv($path_rows; ["dir", "exists", "on_path", "before_usr_bin"]),
        links: parse_tsv($link_rows; ["id", "dest", "mode", "status"]),
        auth: parse_tsv($auth_rows; ["service", "status"])
      }'
  else
    python3 - "$TARGET_OS" "$TARGET_ARCH" "$ACTIVE_PROFILES" "$OVERALL_OK" \
      "$REQ_OK" "$REQ_MISSING" "$OPT_OK" "$OPT_MISSING" \
      "$LINKS_OK" "$LINKS_BROKEN" "$LINKS_SKIPPED" \
      "$TOOL_ROWS" "$PATH_ROWS" "$LINK_ROWS" "$AUTH_ROWS" <<'PY'
import json
import sys

(
    os_name, arch, profiles, overall_ok,
    req_ok, req_missing, opt_ok, opt_missing,
    links_ok, links_broken, links_skipped,
    tool_rows, path_rows, link_rows, auth_rows,
) = sys.argv[1:]

def parse_tsv(text, keys):
    out = []
    for line in text.splitlines():
        if not line:
            continue
        cols = line.split("\t")
        out.append({k: cols[i] for i, k in enumerate(keys)})
    return out

payload = {
    "os": os_name,
    "arch": arch,
    "profiles": profiles.split(","),
    "ok": overall_ok == "true",
    "summary": {
        "required_ok": int(req_ok),
        "required_missing": int(req_missing),
        "optional_ok": int(opt_ok),
        "optional_missing": int(opt_missing),
        "links_ok": int(links_ok),
        "links_broken": int(links_broken),
        "links_skipped": int(links_skipped),
    },
    "tools": parse_tsv(tool_rows, ["id", "cmd", "optional", "status"]),
    "path": parse_tsv(path_rows, ["dir", "exists", "on_path", "before_usr_bin"]),
    "links": parse_tsv(link_rows, ["id", "dest", "mode", "status"]),
    "auth": parse_tsv(auth_rows, ["service", "status"]),
}
print(json.dumps(payload, indent=2))
PY
  fi
  exit "$EXIT_CODE"
fi

printf 'dev_setup doctor (os=%s arch=%s profiles=%s)\n\n' "$TARGET_OS" "$TARGET_ARCH" "$ACTIVE_PROFILES"

printf 'Tools (required ok=%d missing=%d | optional ok=%d missing=%d):\n' "$REQ_OK" "$REQ_MISSING" "$OPT_OK" "$OPT_MISSING"
while IFS=$'\t' read -r id cmd optional status; do
  [ -z "$id" ] && continue
  printf '  %-22s %-18s %s\n' "$id" "$cmd" "$status"
done <<< "$TOOL_ROWS"

printf '\nPATH entries (caller PATH):\n'
while IFS=$'\t' read -r dir exists on_path before_usr_bin; do
  [ -z "$dir" ] && continue
  printf '  %-36s exists=%-5s on_path=%-5s before_usr_bin=%s\n' "$dir" "$exists" "$on_path" "$before_usr_bin"
done <<< "$PATH_ROWS"

printf '\nLinks (ok=%d broken=%d skipped=%d):\n' "$LINKS_OK" "$LINKS_BROKEN" "$LINKS_SKIPPED"
while IFS=$'\t' read -r id dest mode status; do
  [ -z "$id" ] && continue
  printf '  %-26s %-19s %s (%s)\n' "$id" "$mode" "$status" "$dest"
done <<< "$LINK_ROWS"

printf '\nAuth readiness (metadata only):\n'
while IFS=$'\t' read -r svc status; do
  [ -z "$svc" ] && continue
  printf '  %-22s %s\n' "$svc" "$status"
done <<< "$AUTH_ROWS"

printf '\nResult: %s\n' "$([ "$EXIT_CODE" -eq 0 ] && printf 'PASS' || printf 'FAIL')"
exit "$EXIT_CODE"
