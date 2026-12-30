#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

PASS_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '[PASS] %s\n' "$*"
}

fail() {
  printf '[FAIL] %s\n' "$*" >&2
  exit 1
}

assert_empty_dir() {
  local dir="$1"
  local label="$2"
  local entries
  entries="$(find "$dir" -mindepth 1 -maxdepth 2)"
  if [ -n "$entries" ]; then
    fail "$label: expected empty sandbox $dir, found: $entries"
  fi
}

echo "Running hermetic dev_setup tests in $TMP_ROOT (live HOME is never touched)..."

# ---------------------------------------------------------------------------
# Test 1: Fresh --dry-run across macOS and all simulated Linux distros
# ---------------------------------------------------------------------------
MAC_DRY_HOME="$TMP_ROOT/mac-dry"
mkdir -p "$MAC_DRY_HOME"
out="$(HOME="$MAC_DRY_HOME" DEV_SETUP_FORCE_OS=macos "$REPO_ROOT/bootstrap.sh" --dry-run --profile core,dev,ai,cloud,desktop)"
grep -q "Dry-run finished with zero system changes." <<< "$out" || fail "macOS dry-run missing completion message"
assert_empty_dir "$MAC_DRY_HOME" "macOS dry-run"
pass "macOS fresh --dry-run (0 mutations)"

for spec in \
  "ubuntu|debian|apt" \
  "debian||apt" \
  "fedora||dnf" \
  "arch||pacman" \
  "opensuse-tumbleweed|opensuse suse|zypper" \
  "alpine||apk" \
  "custom-linux||none"
do
  IFS='|' read -r distro_id distro_like pkg_mgr <<< "$spec"
  os_rel="$TMP_ROOT/os-release-${distro_id}"
  cat > "$os_rel" <<EOF
ID="${distro_id}"
ID_LIKE="${distro_like}"
EOF
  sandbox="$TMP_ROOT/linux-dry-${distro_id}"
  mkdir -p "$sandbox"
  out="$(
    HOME="$sandbox" \
    DEV_SETUP_FORCE_OS=linux \
    DEV_SETUP_FORCE_HEADLESS=1 \
    DEV_SETUP_OS_RELEASE_FILE="$os_rel" \
    DEV_SETUP_FORCE_PKG_MGR="$pkg_mgr" \
    "$REPO_ROOT/bootstrap.sh" --profile core,dev,ai,cloud --dry-run --no-gui
  )"
  grep -q "Linux distro=${distro_id} pkg_mgr=${pkg_mgr}" <<< "$out" \
    || fail "Linux dry-run ($distro_id) did not detect distro/pkg_mgr"
  assert_empty_dir "$sandbox" "Linux dry-run ($distro_id)"
done
pass "Simulated Linux 6-distro + generic fallback --dry-run (0 mutations)"

# ---------------------------------------------------------------------------
# Test 2: Real hermetic link/template install + backup preservation (macOS)
# ---------------------------------------------------------------------------
MAC_LINK_HOME="$TMP_ROOT/mac-link"
mkdir -p "$MAC_LINK_HOME"
printf '# custom pre-existing zshrc\n' > "$MAC_LINK_HOME/.zshrc"
printf '# custom pre-existing gitignore\n' > "$MAC_LINK_HOME/.gitignore_global"
printf '[user]\n\tname = Custom User\n\temail = custom@example.com\n' > "$MAC_LINK_HOME/.gitconfig"
printf '# machine local override\n' > "$MAC_LINK_HOME/.zshrc.local"

HOME="$MAC_LINK_HOME" DEV_SETUP_FORCE_OS=macos "$REPO_ROOT/bootstrap.sh" --links-only >/dev/null

[ -L "$MAC_LINK_HOME/.zshrc" ] || fail ".zshrc should be a symlink"
[ "$(readlink "$MAC_LINK_HOME/.zshrc")" = "$REPO_ROOT/macos/zshrc" ] || fail ".zshrc symlink target mismatch"
[ -L "$MAC_LINK_HOME/.zprofile" ] || fail ".zprofile should be a symlink"
[ "$(readlink "$MAC_LINK_HOME/.zprofile")" = "$REPO_ROOT/macos/zprofile" ] || fail ".zprofile symlink target mismatch"
[ -L "$MAC_LINK_HOME/.gitignore_global" ] || fail ".gitignore_global should be a symlink"
[ "$(readlink "$MAC_LINK_HOME/.gitignore_global")" = "$REPO_ROOT/shared/git/gitignore_global" ] || fail ".gitignore_global target mismatch"
[ -L "$MAC_LINK_HOME/.config/dev_setup/env.sh" ] || fail "env.sh should be a symlink"
[ -L "$MAC_LINK_HOME/Library/Application Support/Code/User/settings.json" ] || fail "VS Code settings should be a symlink"

# Verify timestamped backups preserved pre-existing content
zshrc_bak="$(find "$MAC_LINK_HOME" -maxdepth 1 -name '.zshrc.bak.*' | head -n 1)"
[ -n "$zshrc_bak" ] || fail "Expected timestamped backup for pre-existing .zshrc"
grep -q "custom pre-existing zshrc" "$zshrc_bak" || fail "Backup .zshrc content mismatch"

gi_bak="$(find "$MAC_LINK_HOME" -maxdepth 1 -name '.gitignore_global.bak.*' | head -n 1)"
[ -n "$gi_bak" ] || fail "Expected timestamped backup for pre-existing .gitignore_global"
grep -q "custom pre-existing gitignore" "$gi_bak" || fail "Backup .gitignore_global content mismatch"

# Verify ~/.gitconfig and ~/.zshrc.local were NOT clobbered
[ ! -L "$MAC_LINK_HOME/.gitconfig" ] || fail ".gitconfig must never be replaced with a symlink"
grep -q "Custom User" "$MAC_LINK_HOME/.gitconfig" || fail "Pre-existing .gitconfig was clobbered"
[ -z "$(find "$MAC_LINK_HOME" -maxdepth 1 -name '.gitconfig.bak.*')" ] || fail "Pre-existing .gitconfig should not be backed up/replaced"
grep -q "machine local override" "$MAC_LINK_HOME/.zshrc.local" || fail ".zshrc.local was modified"
pass "Hermetic link install + timestamped backup + .gitconfig/.zshrc.local preservation"

# Verify fresh template creation when ~/.gitconfig does not exist
FRESH_HOME="$TMP_ROOT/fresh-template"
mkdir -p "$FRESH_HOME"
HOME="$FRESH_HOME" DEV_SETUP_FORCE_OS=linux "$REPO_ROOT/bootstrap.sh" --links-only --no-gui >/dev/null
[ -f "$FRESH_HOME/.gitconfig" ] && [ ! -L "$FRESH_HOME/.gitconfig" ] || fail "Missing template .gitconfig creation"
grep -q "autocrlf = input" "$FRESH_HOME/.gitconfig" || fail "Template .gitconfig missing autocrlf=input"
[ ! -e "$FRESH_HOME/.config/Code/User/settings.json" ] || fail "--no-gui should skip GUI VS Code settings link"
pass "Fresh template-if-missing creation + --no-gui link skipping"

# ---------------------------------------------------------------------------
# Test 3: Strict 2nd-run idempotency (0 mutations, 0 extra backups)
# ---------------------------------------------------------------------------
bak_count_before="$(find "$MAC_LINK_HOME" -maxdepth 1 -name '*.bak.*' | wc -l | tr -d '[:space:]')"
out2="$(HOME="$MAC_LINK_HOME" DEV_SETUP_FORCE_OS=macos "$REPO_ROOT/bootstrap.sh" --links-only)"
bak_count_after="$(find "$MAC_LINK_HOME" -maxdepth 1 -name '*.bak.*' | wc -l | tr -d '[:space:]')"

grep -q "links summary: created=0 backed_up=0" <<< "$out2" || fail "2nd run was not a 0-mutation no-op: $out2"
[ "$bak_count_before" = "$bak_count_after" ] || fail "2nd run created extra backups ($bak_count_before -> $bak_count_after)"
pass "Strict 2nd-run idempotency (0 mutations, 0 extra backups)"

# ---------------------------------------------------------------------------
# Test 4: doctor.sh JSON output and exit status (fail when missing, pass when mocked)
# ---------------------------------------------------------------------------
DOC_HOME="$TMP_ROOT/doctor-home"
mkdir -p "$DOC_HOME/.local/bin" "$DOC_HOME/.agents/bin"

# 4a: Missing tools + missing links + missing caller PATH -> non-zero exit + valid JSON
set +e
doc_fail_json="$(
  HOME="$DOC_HOME" \
  DEV_SETUP_FORCE_OS=linux \
  PATH="$(dirname "$(command -v jq)"):/usr/bin:/bin" \
  "$REPO_ROOT/scripts/doctor.sh" --profile core --no-gui --json
)"
doc_fail_rc=$?
set -e
[ "$doc_fail_rc" -ne 0 ] || fail "doctor.sh should exit non-zero when required links/tools are missing"
printf '%s' "$doc_fail_json" | jq -e '.ok == false and .summary.links_broken > 0 and ([.path[] | select(.dir | endswith("/.local/bin"))][0].on_path == "false")' >/dev/null \
  || fail "doctor.sh failure JSON invalid or masked caller PATH: $doc_fail_json"

# 4b: Install links + mock all core commands -> exit 0 + valid JSON with ok=true
HOME="$DOC_HOME" DEV_SETUP_FORCE_OS=linux "$REPO_ROOT/bootstrap.sh" --links-only --no-gui >/dev/null
for cmd in git gh curl jq rg fd fzf gitleaks shellcheck python3 uv; do
  if [ "$cmd" = "jq" ] || [ "$cmd" = "python3" ] || [ "$cmd" = "git" ]; then
    ln -sf "$(command -v "$cmd")" "$DOC_HOME/.local/bin/$cmd"
    continue
  fi
  cat > "$DOC_HOME/.local/bin/$cmd" <<'EOF'
#!/usr/bin/env sh
exit 0
EOF
  chmod +x "$DOC_HOME/.local/bin/$cmd"
done

doc_pass_json="$(
  HOME="$DOC_HOME" \
  DEV_SETUP_FORCE_OS=linux \
  PATH="$DOC_HOME/.local/bin:$DOC_HOME/.agents/bin:$PATH" \
  "$REPO_ROOT/scripts/doctor.sh" --profile core --no-gui --json
)"
printf '%s' "$doc_pass_json" | jq -e '.ok == true and .summary.required_missing == 0 and .summary.links_broken == 0 and ([.path[] | select(.dir | endswith("/.local/bin"))][0].before_usr_bin == "true")' >/dev/null \
  || fail "doctor.sh pass JSON invalid: $doc_pass_json"

# Also check bootstrap.sh --check forwarding (both with flags and bare --check for Bash 3.2 safety)
HOME="$DOC_HOME" DEV_SETUP_FORCE_OS=linux PATH="$DOC_HOME/.local/bin:$DOC_HOME/.agents/bin:$PATH" \
  "$REPO_ROOT/bootstrap.sh" --check --profile core --no-gui >/dev/null
set +e
bare_check_out="$(HOME="$DOC_HOME" DEV_SETUP_FORCE_OS=linux "$REPO_ROOT/bootstrap.sh" --check 2>&1)"
bare_check_rc=$?
set -e
if grep -q "unbound variable" <<< "$bare_check_out"; then
  fail "bootstrap.sh --check crashed with unbound variable: $bare_check_out"
fi
[ "$bare_check_rc" -eq 0 ] || [ "$bare_check_rc" -eq 1 ] || fail "bootstrap.sh --check returned unexpected exit code $bare_check_rc"
pass "doctor.sh JSON schema, caller PATH order audit, fail/pass exit codes, and bootstrap.sh --check forwarding"

# ---------------------------------------------------------------------------
# Test 5: Non-root / headless / missing-sudo fallback
# ---------------------------------------------------------------------------
NOSUDO_HOME="$TMP_ROOT/nosudo-home"
mkdir -p "$NOSUDO_HOME"
os_rel_nosudo="$TMP_ROOT/os-release-nosudo"
printf 'ID=ubuntu\nID_LIKE=debian\n' > "$os_rel_nosudo"

nosudo_out="$(
  HOME="$NOSUDO_HOME" \
  DEV_SETUP_FORCE_OS=linux \
  DEV_SETUP_FORCE_HEADLESS=1 \
  DEV_SETUP_FORCE_NO_SUDO=1 \
  DEV_SETUP_OS_RELEASE_FILE="$os_rel_nosudo" \
  DEV_SETUP_FORCE_PKG_MGR=apt \
  "$REPO_ROOT/bootstrap.sh" --dry-run 2>&1
)"
grep -q "privilege=none" <<< "$nosudo_out" || fail "Expected privilege=none under missing-sudo fallback"
grep -q "profiles=core,dev,ai,cloud " <<< "$nosudo_out" || fail "Headless default should exclude desktop profile"
assert_empty_dir "$NOSUDO_HOME" "missing-sudo dry-run"
pass "Non-root / headless / missing-sudo graceful fallback"

# ---------------------------------------------------------------------------
# Test 6: Backward-compatible wrapper + sync-skills dry-run
# ---------------------------------------------------------------------------
WRAP_HOME="$TMP_ROOT/wrap-home"
mkdir -p "$WRAP_HOME"
HOME="$WRAP_HOME" DEV_SETUP_FORCE_OS=macos "$REPO_ROOT/macos/setup.sh" --dry-run --profile core >/dev/null
assert_empty_dir "$WRAP_HOME" "macos/setup.sh wrapper dry-run"

mkdir -p "$WRAP_HOME/.config/dev_setup"
printf 'example-org/local-only-skill\n' > "$WRAP_HOME/.config/dev_setup/skills.local.txt"
skills_out="$(HOME="$WRAP_HOME" XDG_CONFIG_HOME="$WRAP_HOME/.config" "$REPO_ROOT/shared/ai/sync-skills.sh" --core-only --dry-run)"
grep -q "cloudflare/skills" <<< "$skills_out" || fail "sync-skills --core-only missing core skill"
grep -q "example-org/local-only-skill" <<< "$skills_out" || fail "sync-skills should include local override file"
if grep -q "better-auth/skills" <<< "$skills_out"; then
  fail "sync-skills --core-only should skip [optional] skills"
fi
pass "macos/setup.sh wrapper + public-only sync-skills.sh --dry-run"

printf '\nALL %d HERMETIC TESTS PASSED.\n' "$PASS_COUNT"
