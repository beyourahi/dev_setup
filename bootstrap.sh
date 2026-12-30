#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=lib/common.sh
. "$REPO_ROOT/lib/common.sh"
# shellcheck source=lib/link.sh
. "$REPO_ROOT/lib/link.sh"
# shellcheck source=lib/linux-pkg.sh
. "$REPO_ROOT/lib/linux-pkg.sh"

PROFILE_ARG=""
DRY_RUN=0
NO_GUI=0
CHECK_MODE=0
LINKS_ONLY=0

usage() {
  cat <<'EOF'
Usage: bootstrap.sh [options]

Options:
  --profile <list>   Comma-separated profiles: core,dev,ai,cloud,desktop
                     Default: core,dev,ai,cloud (headless) or +desktop (GUI)
  --dry-run          Show planned actions without modifying the system
  --no-gui           Skip desktop apps and GUI-only config links
  --check            Run doctor audit instead of installing
  --links-only       Apply declarative config links/templates only
  -h, --help         Show this help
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
    --dry-run)
      DRY_RUN=1
      ;;
    --no-gui)
      NO_GUI=1
      ;;
    --check)
      CHECK_MODE=1
      ;;
    --links-only)
      LINKS_ONLY=1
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

export DRY_RUN NO_GUI

TARGET_OS="$(detect_os)"
TARGET_ARCH="$(detect_arch)"

if [ "$TARGET_OS" = "unknown" ]; then
  log_err "Unsupported OS: $(uname -s). Use bootstrap.ps1 on Windows."
  exit 1
fi

if [ "$CHECK_MODE" -eq 1 ]; then
  doctor_args=()
  [ -n "$PROFILE_ARG" ] && doctor_args+=(--profile "$PROFILE_ARG")
  [ "$NO_GUI" -eq 1 ] && doctor_args+=(--no-gui)
  if [ "${#doctor_args[@]}" -gt 0 ]; then
    exec "$REPO_ROOT/scripts/doctor.sh" "${doctor_args[@]}"
  else
    exec "$REPO_ROOT/scripts/doctor.sh"
  fi
fi

ACTIVE_PROFILES="$(resolve_profiles "$PROFILE_ARG" "$TARGET_OS" "$NO_GUI")"

ensure_user_paths

if [ "$DRY_RUN" -eq 0 ]; then
  mkdir -p "$HOME/.local/bin" "$HOME/.agents/bin"
  ensure_user_paths
fi

log_step "dev_setup bootstrap (os=$TARGET_OS arch=$TARGET_ARCH profiles=$ACTIVE_PROFILES dry_run=$DRY_RUN no_gui=$NO_GUI links_only=$LINKS_ONLY)"

install_macos_packages() {
  if ! command -v brew >/dev/null 2>&1; then
    log_step "Installing Homebrew"
    if [ "$DRY_RUN" -eq 1 ]; then
      printf '[dry-run] install Homebrew via https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh\n'
    else
      NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
      if [ -x /opt/homebrew/bin/brew ]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
      elif [ -x /usr/local/bin/brew ]; then
        eval "$(/usr/local/bin/brew shellenv)"
      fi
    fi
  fi

  if [ "$DRY_RUN" -eq 0 ] \
    && ! command -v jq >/dev/null 2>&1 \
    && ! { command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; }; then
    log_step "Installing jq prerequisite via Homebrew"
    brew install jq
  fi

  local manifest_file="$REPO_ROOT/manifest/packages.json"
  local rows
  rows="$(manifest_query_packages "$manifest_file" "macos" "$ACTIVE_PROFILES")"

  local installed_casks=""
  if [ "$DRY_RUN" -eq 0 ] && command -v brew >/dev/null 2>&1; then
    installed_casks="$(brew list --cask 2>/dev/null || true)"
  fi

  local need_tap=0
  local brews=""
  local casks=""
  local id check_cmd _optional brew_pkg brew_cask _apt_p _dnf_p _pac_p _zyp_p _apk_p _bun_g _npm_g _installer

  while IFS=$'\t' read -r id check_cmd _optional brew_pkg brew_cask _apt_p _dnf_p _pac_p _zyp_p _apk_p _bun_g _npm_g _installer; do
    [ -z "$id" ] && continue
    if [ "$check_cmd" != "-" ] && command -v "$check_cmd" >/dev/null 2>&1; then
      continue
    fi
    if [ "$brew_pkg" != "-" ]; then
      case "$brew_pkg" in
        */*/*) need_tap=1 ;;
      esac
      brews="${brews:+$brews }$brew_pkg"
    fi
    if [ "$brew_cask" != "-" ] && [ "$NO_GUI" -eq 0 ]; then
      if [ -n "$installed_casks" ] && grep -qx "$brew_cask" <<< "$installed_casks"; then
        continue
      fi
      casks="${casks:+$casks }$brew_cask"
    fi
  done <<< "$rows"

  if [ "$need_tap" -eq 1 ]; then
    run_cmd brew tap anomalyco/tap || log_warn "Could not tap anomalyco/tap"
  fi
  if [ -n "$brews" ]; then
    log_step "Installing Homebrew formulae"
    # shellcheck disable=SC2086
    run_cmd brew install $brews || log_warn "Some Homebrew formulae failed; fallback installers will run if available."
  fi
  if [ -n "$casks" ]; then
    log_step "Installing Homebrew casks"
    # shellcheck disable=SC2086
    run_cmd brew install --cask $casks || log_warn "Some Homebrew casks failed to install."
  fi

  if profile_enabled "core" "$ACTIVE_PROFILES" && command -v zsh >/dev/null 2>&1; then
    if [ ! -d "$HOME/.oh-my-zsh" ]; then
      log_step "Installing Oh My Zsh"
      if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] install Oh My Zsh into %s/.oh-my-zsh\n' "$HOME"
      else
        RUNZSH=no CHSH=no KEEP_ZSHRC=yes sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
      fi
    fi

    local zsh_custom="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
    local plugin_spec name url target
    for plugin_spec in \
      "zsh-autosuggestions|https://github.com/zsh-users/zsh-autosuggestions.git" \
      "zsh-syntax-highlighting|https://github.com/zsh-users/zsh-syntax-highlighting.git"
    do
      name="${plugin_spec%%|*}"
      url="${plugin_spec#*|}"
      target="$zsh_custom/plugins/$name"
      if [ ! -d "$target" ]; then
        run_cmd git clone --depth=1 "$url" "$target" || log_warn "Could not clone zsh plugin $name"
      fi
    done
  fi
}

install_linux_native_packages() {
  detect_linux_distro
  detect_linux_pkg_mgr
  log_info "Linux distro=$LINUX_DISTRO_ID pkg_mgr=$LINUX_PKG_MGR privilege=$(privilege_mode)"

  linux_install_bootstrap_deps

  local manifest_file="$REPO_ROOT/manifest/packages.json"
  local rows
  rows="$(manifest_query_packages "$manifest_file" "linux" "$ACTIVE_PROFILES")"

  local native_pkgs=""
  local id check_cmd _optional _brew_pkg _brew_cask apt_p dnf_p pac_p zyp_p apk_p _bun_g _npm_g _installer
  local chosen=""

  while IFS=$'\t' read -r id check_cmd _optional _brew_pkg _brew_cask apt_p dnf_p pac_p zyp_p apk_p _bun_g _npm_g _installer; do
    [ -z "$id" ] && continue
    if [ "$check_cmd" != "-" ] && command -v "$check_cmd" >/dev/null 2>&1; then
      continue
    fi
    case "$LINUX_PKG_MGR" in
      apt) chosen="$apt_p" ;;
      dnf) chosen="$dnf_p" ;;
      pacman) chosen="$pac_p" ;;
      zypper) chosen="$zyp_p" ;;
      apk) chosen="$apk_p" ;;
      *) chosen="-" ;;
    esac
    if [ "$chosen" != "-" ]; then
      native_pkgs="${native_pkgs:+$native_pkgs }$chosen"
    fi
  done <<< "$rows"

  linux_install_packages "$native_pkgs"
  linux_apply_distro_quirks
}

install_userspace_and_js_packages() {
  local manifest_file="$REPO_ROOT/manifest/packages.json"
  local rows
  rows="$(manifest_query_packages "$manifest_file" "$TARGET_OS" "$ACTIVE_PROFILES")"

  local id check_cmd _optional _brew_pkg _brew_cask _apt_p _dnf_p _pac_p _zyp_p _apk_p bun_g npm_g installer
  local bun_globals=""
  local npm_globals=""

  # Pass 1: official static/user-space installers for anything still missing.
  while IFS=$'\t' read -r id check_cmd _optional _brew_pkg _brew_cask _apt_p _dnf_p _pac_p _zyp_p _apk_p bun_g npm_g installer; do
    [ -z "$id" ] && continue
    if [ "$check_cmd" != "-" ] && command -v "$check_cmd" >/dev/null 2>&1; then
      continue
    fi
    if [ "$installer" != "-" ]; then
      install_via_installer "$installer" "$TARGET_OS" "$TARGET_ARCH" || log_warn "Installer '$installer' for '$id' did not complete."
      ensure_user_paths
    fi
  done <<< "$rows"

  # Pass 2: global JS CLIs (prefer bun, fall back to npm).
  while IFS=$'\t' read -r id check_cmd _optional _brew_pkg _brew_cask _apt_p _dnf_p _pac_p _zyp_p _apk_p bun_g npm_g installer; do
    [ -z "$id" ] && continue
    if [ "$check_cmd" != "-" ] && command -v "$check_cmd" >/dev/null 2>&1; then
      continue
    fi
    if [ "$bun_g" != "-" ] && { command -v bun >/dev/null 2>&1 || [ "$DRY_RUN" -eq 1 ]; }; then
      bun_globals="${bun_globals:+$bun_globals }$bun_g"
    elif [ "$npm_g" != "-" ]; then
      npm_globals="${npm_globals:+$npm_globals }$npm_g"
    fi
  done <<< "$rows"

  if [ -n "$bun_globals" ]; then
    log_step "Installing global JS CLIs via bun"
    # shellcheck disable=SC2086
    run_cmd bun add -g $bun_globals || log_warn "Some bun global packages failed to install."
  fi

  if [ -n "$npm_globals" ]; then
    if command -v npm >/dev/null 2>&1 || [ "$DRY_RUN" -eq 1 ]; then
      log_step "Installing global JS CLIs via npm"
      # shellcheck disable=SC2086
      run_cmd npm install -g $npm_globals || log_warn "Some npm global packages failed to install."
    else
      log_warn "npm not installed; skipping npm globals ($npm_globals)."
    fi
  fi
}

install_vscode_extensions() {
  [ "$NO_GUI" -eq 1 ] && return 0
  profile_enabled "desktop" "$ACTIVE_PROFILES" || return 0
  command -v code >/dev/null 2>&1 || return 0

  local ext_file="$REPO_ROOT/shared/vscode/extensions.txt"
  [ -f "$ext_file" ] || return 0

  log_step "Installing VS Code extensions"
  local ext
  while IFS= read -r ext || [ -n "$ext" ]; do
    ext="${ext%%#*}"
    ext="${ext#"${ext%%[![:space:]]*}"}"
    ext="${ext%"${ext##*[![:space:]]}"}"
    [ -z "$ext" ] && continue
    run_cmd code --install-extension "$ext" --force >/dev/null || true
  done < "$ext_file"
}

if [ "$LINKS_ONLY" -eq 0 ]; then
  if [ "$TARGET_OS" = "macos" ]; then
    install_macos_packages
  else
    install_linux_native_packages
  fi
  install_userspace_and_js_packages
fi

log_step "Applying declarative config links"
apply_declarative_links "$REPO_ROOT" "$TARGET_OS"

if [ "$LINKS_ONLY" -eq 0 ]; then
  install_vscode_extensions
fi

log_step "Bootstrap complete"
if [ "$DRY_RUN" -eq 1 ]; then
  log_info "Dry-run finished with zero system changes."
else
  log_info "Run './scripts/doctor.sh --profile $ACTIVE_PROFILES' to audit tools, PATH, links, and auth readiness."
fi
