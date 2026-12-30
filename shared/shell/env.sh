# Shared POSIX shell environment for macOS and Linux.
# Source from ~/.zprofile, ~/.zshrc, ~/.profile, or ~/.bashrc.

_dev_setup_prepend_path() {
  case ":$PATH:" in
    *":$1:"*) ;;
    *) [ -d "$1" ] && PATH="$1:$PATH" ;;
  esac
}

if [ -x /opt/homebrew/bin/brew ]; then
  _dev_setup_prepend_path "/opt/homebrew/sbin"
  _dev_setup_prepend_path "/opt/homebrew/bin"
elif [ -x /usr/local/bin/brew ]; then
  _dev_setup_prepend_path "/usr/local/sbin"
  _dev_setup_prepend_path "/usr/local/bin"
fi

_dev_setup_prepend_path "$HOME/.cargo/bin"
_dev_setup_prepend_path "$HOME/.bun/bin"
_dev_setup_prepend_path "$HOME/.agents/bin"
_dev_setup_prepend_path "$HOME/.local/bin"

export PATH
unset -f _dev_setup_prepend_path
