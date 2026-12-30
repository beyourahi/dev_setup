#!/usr/bin/env bash
# Linux distro detection, native package manager adapter, quirks, and user-space installers.
# Requires lib/common.sh to be sourced first.

LINUX_DISTRO_ID="unknown"
LINUX_DISTRO_LIKE=""
LINUX_PKG_MGR="none"
LINUX_PKG_UPDATED=0

detect_linux_distro() {
  local os_release="${DEV_SETUP_OS_RELEASE_FILE:-/etc/os-release}"
  LINUX_DISTRO_ID="unknown"
  export LINUX_DISTRO_LIKE=""

  if [ -r "$os_release" ]; then
    local line val
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        ID=*)
          val="${line#ID=}"
          val="${val%\"}"
          val="${val#\"}"
          val="${val%\'}"
          val="${val#\'}"
          LINUX_DISTRO_ID="$val"
          ;;
        ID_LIKE=*)
          val="${line#ID_LIKE=}"
          val="${val%\"}"
          val="${val#\"}"
          val="${val%\'}"
          val="${val#\'}"
          LINUX_DISTRO_LIKE="$val"
          ;;
      esac
    done < "$os_release"
  fi
}

detect_linux_pkg_mgr() {
  if [ -n "${DEV_SETUP_FORCE_PKG_MGR:-}" ]; then
    LINUX_PKG_MGR="$DEV_SETUP_FORCE_PKG_MGR"
    return 0
  fi

  if command -v apt-get >/dev/null 2>&1; then
    LINUX_PKG_MGR="apt"
  elif command -v dnf >/dev/null 2>&1; then
    LINUX_PKG_MGR="dnf"
  elif command -v pacman >/dev/null 2>&1; then
    LINUX_PKG_MGR="pacman"
  elif command -v zypper >/dev/null 2>&1; then
    LINUX_PKG_MGR="zypper"
  elif command -v apk >/dev/null 2>&1; then
    LINUX_PKG_MGR="apk"
  else
    LINUX_PKG_MGR="none"
  fi
}

linux_pkg_update_once() {
  [ "$LINUX_PKG_UPDATED" -eq 1 ] && return 0
  [ "$LINUX_PKG_MGR" = "none" ] && return 0

  case "$LINUX_PKG_MGR" in
    apt)
      run_privileged env DEBIAN_FRONTEND=noninteractive apt-get update -qq || return $?
      ;;
    dnf)
      # dnf refreshes metadata automatically on install.
      :
      ;;
    pacman)
      run_privileged pacman -Syu --noconfirm || return $?
      ;;
    zypper)
      run_privileged zypper --non-interactive refresh || return $?
      ;;
    apk)
      run_privileged apk update || return $?
      ;;
  esac
  LINUX_PKG_UPDATED=1
}

linux_pkg_install_raw() {
  [ "$#" -eq 0 ] && return 0
  [ "$LINUX_PKG_MGR" = "none" ] && return 126

  linux_pkg_update_once || return $?

  case "$LINUX_PKG_MGR" in
    apt)
      run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@"
      ;;
    dnf)
      run_privileged dnf install -y -q "$@"
      ;;
    pacman)
      run_privileged pacman -S --needed --noconfirm "$@"
      ;;
    zypper)
      run_privileged zypper --non-interactive install --no-recommends "$@"
      ;;
    apk)
      run_privileged apk add --no-cache "$@"
      ;;
    *)
      return 126
      ;;
  esac
}

# Install minimal tools needed to parse JSON manifests and unpack static fallbacks.
linux_install_bootstrap_deps() {
  [ "${DRY_RUN:-0}" -eq 1 ] && return 0
  [ "$LINUX_PKG_MGR" = "none" ] && return 0
  [ "$(privilege_mode)" = "none" ] && return 0

  local missing=""
  if [ ! -s /etc/ssl/certs/ca-certificates.crt ] \
    && [ ! -s /etc/pki/tls/certs/ca-bundle.crt ] \
    && [ ! -s /var/lib/ca-certificates/ca-bundle.pem ] \
    && [ ! -s /etc/ssl/ca-bundle.pem ]; then
    case "$LINUX_PKG_MGR" in
      zypper) missing="${missing:+$missing }ca-certificates ca-certificates-mozilla" ;;
      *) missing="${missing:+$missing }ca-certificates" ;;
    esac
  fi
  command -v curl >/dev/null 2>&1 || missing="${missing:+$missing }curl"
  if ! command -v jq >/dev/null 2>&1 && ! { command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; }; then
    missing="${missing:+$missing }jq"
  fi
  command -v tar >/dev/null 2>&1 || missing="${missing:+$missing }tar"
  command -v gzip >/dev/null 2>&1 || missing="${missing:+$missing }gzip"
  command -v xz >/dev/null 2>&1 || missing="${missing:+$missing }$(
    case "$LINUX_PKG_MGR" in
      apt) printf 'xz-utils' ;;
      *) printf 'xz' ;;
    esac
  )"
  command -v unzip >/dev/null 2>&1 || missing="${missing:+$missing }unzip"

  [ -z "$missing" ] && return 0
  log_step "Installing minimal bootstrap prerequisites ($LINUX_PKG_MGR)"
  # shellcheck disable=SC2086
  if ! linux_pkg_install_raw $missing; then
    log_warn "Batch prerequisite install failed; retrying individually..."
    local dep
    for dep in $missing; do
      linux_pkg_install_raw "$dep" || log_warn "Could not install prerequisite '$dep'; continuing."
    done
  fi
}

linux_install_packages() {
  local pkg_list="$1"
  [ -z "$pkg_list" ] && return 0

  if [ "$LINUX_PKG_MGR" = "none" ]; then
    log_warn "No supported Linux package manager detected ($LINUX_DISTRO_ID); falling back to user-space installers."
    return 0
  fi

  local mode
  mode="$(privilege_mode)"
  if [ "$mode" = "none" ]; then
    log_warn "Non-root without sudo; skipping $LINUX_PKG_MGR packages ($pkg_list) and using user-space installers where available."
    return 0
  fi

  log_step "Installing native packages via $LINUX_PKG_MGR ($LINUX_DISTRO_ID)"
  # shellcheck disable=SC2086
  if ! linux_pkg_install_raw $pkg_list; then
    log_warn "Batch $LINUX_PKG_MGR install had errors; retrying per package so fallbacks can handle missing ones."
    local p
    for p in $pkg_list; do
      linux_pkg_install_raw "$p" || log_warn "Native package '$p' unavailable via $LINUX_PKG_MGR; will check fallback installer."
    done
  fi
}

linux_apply_distro_quirks() {
  # Debian/Ubuntu install fd-find as 'fdfind' rather than 'fd'.
  if ! command -v fd >/dev/null 2>&1 && command -v fdfind >/dev/null 2>&1; then
    local fdfind_bin
    fdfind_bin="$(command -v fdfind)"
    local target="$HOME/.local/bin/fd"
    if [ -L "$target" ] && [ "$(readlink "$target")" = "$fdfind_bin" ]; then
      return 0
    fi
    if [ "${DRY_RUN:-0}" -eq 1 ]; then
      printf '[dry-run] ln -sf %s %s\n' "$fdfind_bin" "$target"
    else
      mkdir -p "$HOME/.local/bin"
      ln -sf "$fdfind_bin" "$target"
      log_info "quirk: linked $target -> $fdfind_bin"
    fi
  fi
}

github_latest_tag() {
  local repo="$1"
  local fallback="$2"
  local tag=""
  if command -v curl >/dev/null 2>&1; then
    local json
    json="$(curl -fsSL --connect-timeout 10 "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null || true)"
    if [ -n "$json" ]; then
      if command -v jq >/dev/null 2>&1; then
        tag="$(printf '%s' "$json" | jq -r '.tag_name // empty' 2>/dev/null || true)"
      elif command -v python3 >/dev/null 2>&1; then
        tag="$(printf '%s' "$json" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tag_name",""))' 2>/dev/null || true)"
      fi
    fi
  fi
  if [ -n "$tag" ]; then
    printf '%s\n' "$tag"
  else
    printf '%s\n' "$fallback"
  fi
}

install_gitleaks_binary() {
  local target_os="$1"
  local arch="$2"
  local gl_os gl_arch
  case "$target_os" in
    linux) gl_os="linux" ;;
    macos) gl_os="darwin" ;;
    *) log_warn "gitleaks binary installer unsupported on $target_os"; return 1 ;;
  esac
  case "$arch" in
    amd64) gl_arch="x64" ;;
    arm64) gl_arch="arm64" ;;
    *) log_warn "gitleaks binary installer unsupported arch $arch"; return 1 ;;
  esac

  if [ "${DRY_RUN:-0}" -eq 1 ]; then
    printf '[dry-run] install gitleaks static binary (%s/%s) -> %s/.local/bin/gitleaks\n' "$gl_os" "$gl_arch" "$HOME"
    return 0
  fi

  local tag ver url tmpdir
  tag="$(github_latest_tag "gitleaks/gitleaks" "v8.24.2")"
  ver="${tag#v}"
  url="https://github.com/gitleaks/gitleaks/releases/download/${tag}/gitleaks_${ver}_${gl_os}_${gl_arch}.tar.gz"
  tmpdir="$(mktemp -d)"
  if curl -fsSL "$url" -o "$tmpdir/gitleaks.tar.gz" && tar -xzf "$tmpdir/gitleaks.tar.gz" -C "$tmpdir" gitleaks; then
    mkdir -p "$HOME/.local/bin"
    install -m 0755 "$tmpdir/gitleaks" "$HOME/.local/bin/gitleaks"
    rm -rf "$tmpdir"
    log_info "Installed gitleaks $tag -> $HOME/.local/bin/gitleaks"
    return 0
  fi
  rm -rf "$tmpdir"
  log_warn "Failed to install gitleaks from $url"
  return 1
}

install_shellcheck_binary() {
  local target_os="$1"
  local arch="$2"
  if [ "$target_os" != "linux" ]; then
    log_warn "shellcheck binary fallback is Linux-only (use Homebrew on macOS)."
    return 1
  fi
  local sc_arch
  case "$arch" in
    amd64) sc_arch="x86_64" ;;
    arm64) sc_arch="aarch64" ;;
    *) log_warn "shellcheck binary unsupported arch $arch"; return 1 ;;
  esac

  if [ "${DRY_RUN:-0}" -eq 1 ]; then
    printf '[dry-run] install shellcheck static binary (linux/%s) -> %s/.local/bin/shellcheck\n' "$sc_arch" "$HOME"
    return 0
  fi

  local ver="v0.10.0"
  local url="https://github.com/koalaman/shellcheck/releases/download/${ver}/shellcheck-${ver}.linux.${sc_arch}.tar.xz"
  local tmpdir
  tmpdir="$(mktemp -d)"
  if curl -fsSL "$url" -o "$tmpdir/sc.tar.xz" && xz -dc "$tmpdir/sc.tar.xz" | tar -xf - -C "$tmpdir"; then
    mkdir -p "$HOME/.local/bin"
    install -m 0755 "$tmpdir/shellcheck-${ver}/shellcheck" "$HOME/.local/bin/shellcheck"
    rm -rf "$tmpdir"
    log_info "Installed shellcheck $ver -> $HOME/.local/bin/shellcheck"
    return 0
  fi
  rm -rf "$tmpdir"
  log_warn "Failed to install shellcheck from $url"
  return 1
}

install_gh_binary() {
  local target_os="$1"
  local arch="$2"
  if [ "$target_os" != "linux" ]; then
    log_warn "gh binary fallback is Linux-only (use Homebrew on macOS)."
    return 1
  fi
  local gh_arch
  case "$arch" in
    amd64) gh_arch="amd64" ;;
    arm64) gh_arch="arm64" ;;
    *) log_warn "gh binary unsupported arch $arch"; return 1 ;;
  esac

  if [ "${DRY_RUN:-0}" -eq 1 ]; then
    printf '[dry-run] install gh static tarball (linux/%s) -> %s/.local/bin/gh\n' "$gh_arch" "$HOME"
    return 0
  fi

  local tag ver url tmpdir
  tag="$(github_latest_tag "cli/cli" "v2.67.0")"
  ver="${tag#v}"
  url="https://github.com/cli/cli/releases/download/${tag}/gh_${ver}_linux_${gh_arch}.tar.gz"
  tmpdir="$(mktemp -d)"
  if curl -fsSL "$url" -o "$tmpdir/gh.tar.gz" && tar -xzf "$tmpdir/gh.tar.gz" -C "$tmpdir"; then
    mkdir -p "$HOME/.local/bin"
    install -m 0755 "$tmpdir/gh_${ver}_linux_${gh_arch}/bin/gh" "$HOME/.local/bin/gh"
    rm -rf "$tmpdir"
    log_info "Installed gh $tag -> $HOME/.local/bin/gh"
    return 0
  fi
  rm -rf "$tmpdir"
  log_warn "Failed to install gh from $url"
  return 1
}

install_via_installer() {
  local installer="$1"
  local target_os="$2"
  local arch="$3"

  case "$installer" in
    uv)
      if [ "${DRY_RUN:-0}" -eq 1 ]; then
        printf '[dry-run] curl -LsSf https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh\n'
      else
        log_info "Installing uv via official installer..."
        curl -LsSf https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh
      fi
      ;;
    bun)
      if [ "${DRY_RUN:-0}" -eq 1 ]; then
        printf '[dry-run] curl -fsSL https://bun.sh/install | env PROFILE=/dev/null bash\n'
      else
        log_info "Installing Bun via official installer..."
        curl -fsSL https://bun.sh/install | env PROFILE=/dev/null bash
      fi
      ;;
    rustup)
      if [ "${DRY_RUN:-0}" -eq 1 ]; then
        printf '[dry-run] curl --proto =https --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path\n'
      else
        log_info "Installing Rustup via official installer..."
        curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path
      fi
      ;;
    claude)
      if [ "${DRY_RUN:-0}" -eq 1 ]; then
        printf '[dry-run] curl -fsSL https://claude.ai/install.sh | bash\n'
      else
        log_info "Installing Claude Code via official installer..."
        curl -fsSL https://claude.ai/install.sh | bash
      fi
      ;;
    opencode)
      if [ "${DRY_RUN:-0}" -eq 1 ]; then
        printf '[dry-run] curl -fsSL https://opencode.ai/install | env OPENCODE_INSTALL_DIR=%s/.local/bin bash -s -- --no-modify-path\n' "$HOME"
      else
        log_info "Installing OpenCode via official installer..."
        mkdir -p "$HOME/.local/bin"
        curl -fsSL https://opencode.ai/install | env OPENCODE_INSTALL_DIR="$HOME/.local/bin" bash -s -- --no-modify-path
      fi
      ;;
    gitleaks)
      install_gitleaks_binary "$target_os" "$arch"
      ;;
    shellcheck)
      install_shellcheck_binary "$target_os" "$arch"
      ;;
    gh)
      install_gh_binary "$target_os" "$arch"
      ;;
    t3|t3-code)
      if [ "$target_os" = "linux" ] && is_headless "$target_os"; then
        log_info "Skipping T3 Code desktop/CLI on headless Linux."
        return 0
      fi
      if [ -d "/Applications/T3 Code (Nightly).app" ] || command -v t3 >/dev/null 2>&1; then
        log_info "T3 Code already installed."
        return 0
      fi
      if [ "${DRY_RUN:-0}" -eq 1 ]; then
        printf '[dry-run] download T3 Code Nightly release from https://github.com/pingdotgg/t3code/releases\n'
      else
        log_warn "Install T3 Code Nightly from https://github.com/pingdotgg/t3code/releases (desktop app bundles the t3 CLI)."
      fi
      ;;
    *)
      log_warn "Unknown installer backend: $installer"
      return 1
      ;;
  esac
}
