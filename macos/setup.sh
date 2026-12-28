#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v brew >/dev/null 2>&1; then
  echo "Installing Homebrew..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  eval "$(/opt/homebrew/bin/brew shellenv)"
fi

echo "Installing Homebrew packages from Brewfile..."
brew bundle --file "$REPO_ROOT/macos/Brewfile"

if [ ! -d "$HOME/.oh-my-zsh" ]; then
  echo "Installing Oh My Zsh..."
  RUNZSH=no CHSH=no sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
fi

ZSH_CUSTOM="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
for plugin_spec in \
  "zsh-autosuggestions|https://github.com/zsh-users/zsh-autosuggestions.git" \
  "zsh-syntax-highlighting|https://github.com/zsh-users/zsh-syntax-highlighting.git"
do
  name="${plugin_spec%%|*}"
  url="${plugin_spec#*|}"
  target="$ZSH_CUSTOM/plugins/$name"
  if [ ! -d "$target" ]; then
    git clone --depth=1 "$url" "$target"
  fi
done

if ! command -v bun >/dev/null 2>&1; then
  echo "Installing Bun..."
  curl -fsSL https://bun.sh/install | bash
fi

if ! command -v uv >/dev/null 2>&1; then
  echo "Installing uv..."
  curl -LsSf https://astral.sh/uv/install.sh | sh
fi

if ! command -v rustup >/dev/null 2>&1; then
  echo "Installing Rustup..."
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
fi

export PATH="$HOME/.bun/bin:$HOME/.cargo/bin:$HOME/.local/bin:$PATH"

echo "Installing global JS/AI CLIs..."
bun add -g lighthouse tasks-axi quota-axi @playwright/cli @trailhq/trail-code
npm install -g cf@latest

echo "Linking shell, git, and VS Code configs..."
ln -sf "$REPO_ROOT/macos/zprofile" "$HOME/.zprofile"
ln -sf "$REPO_ROOT/macos/zshrc" "$HOME/.zshrc"
ln -sf "$REPO_ROOT/shared/git/gitignore_global" "$HOME/.gitignore_global"

if [ ! -f "$HOME/.gitconfig" ]; then
  cp "$REPO_ROOT/shared/git/gitconfig.example" "$HOME/.gitconfig"
  echo "Created ~/.gitconfig from template — fill in your name and email."
fi

VSCODE_USER="$HOME/Library/Application Support/Code/User"
mkdir -p "$VSCODE_USER"
ln -sf "$REPO_ROOT/shared/vscode/settings.json" "$VSCODE_USER/settings.json"

if command -v code >/dev/null 2>&1; then
  while IFS= read -r ext; do
    [ -n "$ext" ] && code --install-extension "$ext" --force >/dev/null || true
  done < "$REPO_ROOT/shared/vscode/extensions.txt"
fi

echo "macOS setup complete. Open a new shell and run: gh auth login"
