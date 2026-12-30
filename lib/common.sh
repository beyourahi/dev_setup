#!/usr/bin/env bash
# Shared helpers for bootstrap.sh, lib/*.sh, and scripts/doctor.sh.
# Compatible with Bash 3.2+ (stock macOS) and Bash 5.x (Linux).

VALID_PROFILES="core dev ai cloud desktop"

log_info() {
  printf '[info] %s\n' "$*"
}

log_step() {
  printf '\n==> %s\n' "$*"
}

log_warn() {
  printf '[warn] %s\n' "$*" >&2
}

log_err() {
  printf '[error] %s\n' "$*" >&2
}

detect_os() {
  if [ -n "${DEV_SETUP_FORCE_OS:-}" ]; then
    printf '%s\n' "$DEV_SETUP_FORCE_OS"
    return 0
  fi
  case "$(uname -s)" in
    Darwin) printf 'macos\n' ;;
    Linux) printf 'linux\n' ;;
    *) printf 'unknown\n' ;;
  esac
}

detect_arch() {
  if [ -n "${DEV_SETUP_FORCE_ARCH:-}" ]; then
    printf '%s\n' "$DEV_SETUP_FORCE_ARCH"
    return 0
  fi
  case "$(uname -m)" in
    x86_64|amd64) printf 'amd64\n' ;;
    arm64|aarch64) printf 'arm64\n' ;;
    *) uname -m ;;
  esac
}

is_headless() {
  local target_os="${1:-$(detect_os)}"
  if [ "${NO_GUI:-0}" -eq 1 ] || [ "${DEV_SETUP_FORCE_HEADLESS:-0}" -eq 1 ]; then
    return 0
  fi
  if [ "$target_os" = "linux" ]; then
    if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
      return 0
    fi
  fi
  return 1
}

prepend_path_if_dir() {
  local dir="$1"
  [ -d "$dir" ] || return 0
  case ":$PATH:" in
    *":$dir:"*) ;;
    *) PATH="$dir:$PATH" ;;
  esac
}

ensure_user_paths() {
  if [ -x /opt/homebrew/bin/brew ]; then
    prepend_path_if_dir "/opt/homebrew/sbin"
    prepend_path_if_dir "/opt/homebrew/bin"
  elif [ -x /usr/local/bin/brew ]; then
    prepend_path_if_dir "/usr/local/sbin"
    prepend_path_if_dir "/usr/local/bin"
  fi
  prepend_path_if_dir "$HOME/.cargo/bin"
  prepend_path_if_dir "$HOME/.bun/bin"
  prepend_path_if_dir "$HOME/.agents/bin"
  prepend_path_if_dir "$HOME/.local/bin"
  export PATH
}

resolve_profiles() {
  local raw="$1"
  local target_os="$2"
  local no_gui="${3:-0}"
  local out=""
  local p

  if [ -z "$raw" ]; then
    if [ "$no_gui" -eq 1 ] || is_headless "$target_os"; then
      raw="core,dev,ai,cloud"
    else
      raw="core,dev,ai,cloud,desktop"
    fi
  fi

  local old_ifs="$IFS"
  IFS=','
  for p in $raw; do
    IFS="$old_ifs"
    p="$(printf '%s' "$p" | tr -d '[:space:]')"
    [ -z "$p" ] && continue
    case " $VALID_PROFILES " in
      *" $p "*) ;;
      *)
        log_err "Unknown profile: $p (valid: core,dev,ai,cloud,desktop)"
        return 1
        ;;
    esac
    if [ "$no_gui" -eq 1 ] && [ "$p" = "desktop" ]; then
      continue
    fi
    case ",$out," in
      *",$p,"*) ;;
      *) out="${out:+$out,}$p" ;;
    esac
  done
  IFS="$old_ifs"

  if [ -z "$out" ]; then
    log_err "No active profiles selected."
    return 1
  fi
  printf '%s\n' "$out"
}

profile_enabled() {
  local target="$1"
  local active_csv="$2"
  case ",$active_csv," in
    *",$target,"*) return 0 ;;
    *) return 1 ;;
  esac
}

privilege_mode() {
  if [ "${DEV_SETUP_FORCE_NO_SUDO:-0}" -eq 1 ]; then
    printf 'none\n'
    return 0
  fi
  if [ "$(id -u)" -eq 0 ]; then
    printf 'root\n'
    return 0
  fi
  if command -v sudo >/dev/null 2>&1; then
    printf 'sudo\n'
    return 0
  fi
  printf 'none\n'
}

run_cmd() {
  if [ "${DRY_RUN:-0}" -eq 1 ]; then
    printf '[dry-run] %s\n' "$*"
    return 0
  fi
  "$@"
}

run_privileged() {
  local mode
  mode="$(privilege_mode)"
  if [ "${DRY_RUN:-0}" -eq 1 ]; then
    if [ "$mode" = "sudo" ]; then
      printf '[dry-run] sudo %s\n' "$*"
    elif [ "$mode" = "root" ]; then
      printf '[dry-run] %s\n' "$*"
    else
      printf '[dry-run] [no-sudo] would skip system command: %s\n' "$*"
    fi
    return 0
  fi

  case "$mode" in
    root)
      "$@"
      ;;
    sudo)
      sudo "$@"
      ;;
    *)
      log_warn "No root or sudo available; skipping system command: $*"
      return 126
      ;;
  esac
}

# Emit TSV rows from manifest/packages.json filtered by OS and active profile CSV.
# Columns (sentinel '-' for empty):
# id, check_cmd, optional, brew, brew_cask, apt, dnf, pacman, zypper, apk, bun_global, npm_global, installer
manifest_query_packages() {
  local manifest_file="$1"
  local target_os="$2"
  local active_csv="$3"

  if command -v jq >/dev/null 2>&1; then
    jq -r --arg os "$target_os" --arg csv "$active_csv" '
      ($csv | split(",")) as $active |
      def field($v):
        if $v == null then "-"
        elif ($v | type) == "array" then ($v | join(" "))
        elif ($v | tostring) == "" then "-"
        else ($v | tostring)
        end;
      .packages[]
      | select((.os // ["macos", "linux", "windows"]) | index($os))
      | select([.profiles[] | select(. as $p | $active | index($p))] | length > 0)
      | [
          .id,
          field(.check_cmd),
          (if .optional == true then "true" else "false" end),
          field(.brew),
          field(.brew_cask),
          field(.apt),
          field(.dnf),
          field(.pacman),
          field(.zypper),
          field(.apk),
          field(.bun_global),
          field(.npm_global),
          field(.installer)
        ]
      | @tsv
    ' "$manifest_file"
    return 0
  fi

  if command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; then
    python3 - "$manifest_file" "$target_os" "$active_csv" <<'PY'
import json
import sys

manifest_file, target_os, active_csv = sys.argv[1], sys.argv[2], sys.argv[3]
active = set(p for p in active_csv.split(",") if p)

def field(val):
    if val is None:
        return "-"
    if isinstance(val, list):
        return " ".join(str(x) for x in val) if val else "-"
    s = str(val)
    return s if s else "-"

with open(manifest_file, "r", encoding="utf-8") as fh:
    data = json.load(fh)

for pkg in data.get("packages", []):
    oses = pkg.get("os", ["macos", "linux", "windows"])
    if target_os not in oses:
        continue
    if not any(p in active for p in pkg.get("profiles", [])):
        continue
    row = [
        pkg["id"],
        field(pkg.get("check_cmd")),
        "true" if pkg.get("optional") is True else "false",
        field(pkg.get("brew")),
        field(pkg.get("brew_cask")),
        field(pkg.get("apt")),
        field(pkg.get("dnf")),
        field(pkg.get("pacman")),
        field(pkg.get("zypper")),
        field(pkg.get("apk")),
        field(pkg.get("bun_global")),
        field(pkg.get("npm_global")),
        field(pkg.get("installer")),
    ]
    print("\t".join(row))
PY
    return 0
  fi

  log_err "Neither jq nor python3 is available to parse $manifest_file"
  return 1
}

# Emit TSV rows from manifest/links.json filtered by OS.
# Columns: id, src, dest, mode, gui
manifest_query_links() {
  local links_file="$1"
  local target_os="$2"

  if command -v jq >/dev/null 2>&1; then
    jq -r --arg os "$target_os" '
      .links[]
      | select((.os // ["macos", "linux", "windows"]) | index($os))
      | [
          .id,
          .src,
          .dest,
          .mode,
          (if .gui == true then "true" else "false" end)
        ]
      | @tsv
    ' "$links_file"
    return 0
  fi

  if command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; then
    python3 - "$links_file" "$target_os" <<'PY'
import json
import sys

links_file, target_os = sys.argv[1], sys.argv[2]
with open(links_file, "r", encoding="utf-8") as fh:
    data = json.load(fh)

for item in data.get("links", []):
    if target_os not in item.get("os", ["macos", "linux", "windows"]):
        continue
    row = [
        item["id"],
        item["src"],
        item["dest"],
        item["mode"],
        "true" if item.get("gui") is True else "false",
    ]
    print("\t".join(row))
PY
    return 0
  fi

  log_err "Neither jq nor python3 is available to parse $links_file"
  return 1
}
