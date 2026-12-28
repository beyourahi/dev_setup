# dev_setup

Reproducible cross-platform development setup for **macOS (Apple Silicon)** and **Windows 11**.

## Layout

- `macos/` — Homebrew `Brewfile`, `zprofile`, `zshrc`, and `setup.sh`
- `windows/` — `winget-packages.json`, PowerShell `profile.ps1`, and `setup.ps1`
- `shared/git/` — `gitconfig.example` and `gitignore_global`
- `shared/vscode/` — `settings.json` and `extensions.txt`
- `shared/ai/` — `skills.txt`, `sync-skills.sh`, and `mcp-servers.example.json`
- `scripts/check.sh` — syntax, JSON, and `gitleaks` secret check

## Bootstrap

### macOS

```bash
git clone https://github.com/beyourahi/dev_setup.git ~/dev_setup
cd ~/dev_setup
./macos/setup.sh
```

### Windows (PowerShell)

```powershell
git clone https://github.com/beyourahi/dev_setup.git "$env:USERPROFILE\dev_setup"
cd "$env:USERPROFILE\dev_setup"
.\windows\setup.ps1
```

## Post-Setup (Manual Auth Only)

Secrets and logins are intentionally excluded. After bootstrapping:

1. Copy `shared/git/gitconfig.example` to `~/.gitconfig` and fill in your name and email.
2. Authenticate CLIs locally: `gh auth login`, `wrangler login`, `opencode auth login`, `agy`, and `claude`.
3. Optional AI skills: `./shared/ai/sync-skills.sh`.
4. Put machine-local paths/aliases in `~/.zshrc.local` (macOS) or `~\profile.local.ps1` (Windows).
