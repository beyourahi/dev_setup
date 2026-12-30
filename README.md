# dev_setup

Declarative, idempotent, zero-secret dev bootstrap for **macOS**, **Linux** (Ubuntu/Debian, Fedora/RHEL, Arch, openSUSE, Alpine + generic fallback), and **Windows 11**.

## Quick Start

### macOS & Linux

```bash
git clone https://github.com/beyourahi/dev_setup.git ~/dev_setup && cd ~/dev_setup
./bootstrap.sh
```

Headless / servers (skip GUI apps & links):

```bash
./bootstrap.sh --profile core,dev,ai,cloud --no-gui
```

### Windows (PowerShell 5.1 / 7+)

```powershell
git clone https://github.com/beyourahi/dev_setup.git "$env:USERPROFILE\dev_setup"
cd "$env:USERPROFILE\dev_setup"
.\bootstrap.ps1
```

## Profiles & Modes

- Profiles: `core`, `dev`, `ai`, `cloud`, `desktop` (`--profile core,dev` / `-Profile core,dev`)
- Preview without changes: `./bootstrap.sh --dry-run` / `.\bootstrap.ps1 -DryRun`
- Audit tools, PATH, links & auth readiness: `./scripts/doctor.sh` (`--json`) or `./bootstrap.sh --check` / `.\bootstrap.ps1 -Check`
- Sync public AI skills: `./shared/ai/sync-skills.sh` (`--core-only`, `--dry-run`)

## Layout

- `manifest/` — single source of truth (`packages.json`, `links.json`)
- `bootstrap.sh`, `bootstrap.ps1`, `lib/` — cross-platform installers & backup-safe link engine
- `scripts/` — `generate-manifests.py`, `doctor.sh`, `check.sh`
- `macos/`, `windows/`, `shared/` — generated manifests, shell/editor configs, and thin wrappers (`macos/setup.sh`, `windows/setup.ps1`)
- `tests/test-bootstrap.sh` — hermetic sandbox tests
