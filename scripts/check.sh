#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SHELL_SCRIPTS=(
  "$REPO_ROOT/bootstrap.sh"
  "$REPO_ROOT/lib/common.sh"
  "$REPO_ROOT/lib/link.sh"
  "$REPO_ROOT/lib/linux-pkg.sh"
  "$REPO_ROOT/macos/setup.sh"
  "$REPO_ROOT/scripts/check.sh"
  "$REPO_ROOT/scripts/doctor.sh"
  "$REPO_ROOT/shared/ai/sync-skills.sh"
  "$REPO_ROOT/shared/shell/env.sh"
  "$REPO_ROOT/tests/test-bootstrap.sh"
)

EXEC_SCRIPTS=(
  "$REPO_ROOT/bootstrap.sh"
  "$REPO_ROOT/macos/setup.sh"
  "$REPO_ROOT/scripts/check.sh"
  "$REPO_ROOT/scripts/doctor.sh"
  "$REPO_ROOT/scripts/generate-manifests.py"
  "$REPO_ROOT/shared/ai/sync-skills.sh"
  "$REPO_ROOT/tests/test-bootstrap.sh"
)

JSON_FILES=(
  "$REPO_ROOT/manifest/packages.json"
  "$REPO_ROOT/manifest/links.json"
  "$REPO_ROOT/windows/winget-packages.json"
  "$REPO_ROOT/shared/vscode/settings.json"
  "$REPO_ROOT/shared/ai/mcp-servers.example.json"
)

echo "1. Checking shell script syntax (bash -n, zsh -n, shellcheck)..."
for f in "${SHELL_SCRIPTS[@]}"; do
  bash -n "$f"
done

if command -v shellcheck >/dev/null 2>&1; then
  (
    cd "$REPO_ROOT"
    shellcheck -x -s bash \
      bootstrap.sh \
      lib/common.sh \
      lib/link.sh \
      lib/linux-pkg.sh \
      macos/setup.sh \
      scripts/check.sh \
      scripts/doctor.sh \
      shared/ai/sync-skills.sh \
      tests/test-bootstrap.sh
    shellcheck -s sh shared/shell/env.sh
  )
else
  echo "FAIL: shellcheck is required for verification." >&2
  exit 1
fi

if command -v zsh >/dev/null 2>&1; then
  zsh -n "$REPO_ROOT/macos/zprofile"
  zsh -n "$REPO_ROOT/macos/zshrc"
fi

echo "2. Validating JSON manifests and Python generator..."
for j in "${JSON_FILES[@]}"; do
  jq empty "$j"
done

python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read(), filename=sys.argv[1])' "$REPO_ROOT/scripts/generate-manifests.py"
python3 "$REPO_ROOT/scripts/generate-manifests.py" --check

echo "3. Checking executable permissions and LF line endings..."
for f in "${EXEC_SCRIPTS[@]}"; do
  if [ ! -x "$f" ]; then
    echo "FAIL: Missing executable bit on $f" >&2
    exit 1
  fi
done

python3 - "$REPO_ROOT" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
lf_suffixes = {".sh", ".py", ".json", ".yml", ".yaml", ".md", ".ps1", ".txt"}
lf_names = {"Brewfile", "zprofile", "zshrc", ".gitattributes", ".gitignore", "gitconfig.example", "gitignore_global"}

bad = []
for p in root.rglob("*"):
    if ".git" in p.parts or not p.is_file():
        continue
    if p.suffix in lf_suffixes or p.name in lf_names:
        data = p.read_bytes()
        if b"\r\n" in data:
            bad.append(str(p.relative_to(root)))

if bad:
    for item in bad:
        print(f"FAIL: CRLF line endings detected in {item}", file=sys.stderr)
    sys.exit(1)
PY

echo "4. Scanning for generic PII, personal paths, and secret prefixes..."
python3 - "$REPO_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])

patterns = [
    ("macos-home-path", re.compile(r"/Users/[A-Za-z0-9._-]+")),
    ("windows-home-path", re.compile(r"[A-Za-z]:[/\\]Users[/\\][A-Za-z0-9._-]+")),
    (
        "secret-prefix",
        re.compile(
            r"(?:gh[pousr]_[A-Za-z0-9]{10,}|github_pat_[A-Za-z0-9_]{10,}"
            r"|sk-[A-Za-z0-9]{16,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,}"
            r"|AIza[0-9A-Za-z_-]{35}|ntn_[A-Za-z0-9]{10,}"
            r"|-----BEGIN (?:RSA |EC |OPENSSH |DSA |PGP )?PRIVATE KEY-----)"
        ),
    ),
]

email_re = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
allowed_email_domains = {
    "example.com",
    "example.org",
    "example.net",
    "localhost",
    "users.noreply.github.com",
}

findings = []

for p in sorted(root.rglob("*")):
    if ".git" in p.parts or not p.is_file():
        continue
    try:
        text = p.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        continue

    rel = p.relative_to(root)
    for lineno, line in enumerate(text.splitlines(), start=1):
        for label, rx in patterns:
            if rx.search(line):
                findings.append(f"{rel}:{lineno}: [{label}]")
        for m in email_re.finditer(line):
            addr = m.group(0)
            domain = addr.split("@", 1)[1].lower()
            if domain not in allowed_email_domains:
                findings.append(f"{rel}:{lineno}: [email-address]")

if findings:
    for item in findings:
        print(f"FAIL: Disallowed PII/secret pattern at {item}", file=sys.stderr)
    sys.exit(1)
PY

echo "5. Running gitleaks secret scan (working tree + git history)..."
if command -v gitleaks >/dev/null 2>&1; then
  gitleaks detect --no-git --source "$REPO_ROOT" --exit-code 1
  if [ -d "$REPO_ROOT/.git" ]; then
    gitleaks detect --source "$REPO_ROOT" --exit-code 1
  fi
else
  echo "FAIL: gitleaks is required for secret scanning." >&2
  exit 1
fi

echo "PASS: All syntax, manifest, line-ending, PII, and gitleaks checks passed."
