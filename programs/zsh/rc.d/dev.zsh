# -----------------
#  Python (uv)
# -----------------
alias pyrun="uv run"
alias pyadd="uv add"
alias pyinit="uv init"
alias pyin="uv sync"
alias pyshell="uv shell"
alias pyrm="rm -rf .venv"
alias pyfreeze="uv pip freeze > requirements.txt"

# -----------------
#  Kubernetes
# -----------------
alias k="kubectl"

# -----------------
#  ni
# -----------------
export NI_DEFAULT_AGENT="pnpm"
export NI_GLOBAL_AGENT="pnpm"

# -----------------
#  Dotfiles
# -----------------
# Pull this repo, apply it (Nix packages pinned in flake.lock; activation only when
# something changed), upgrade Homebrew apps, and install and upgrade mise tools. Every
# phase is timed (nix/dotup.py); the full output of a run is in ~/.local/state/dotup.
# --no-upgrade (-nu) only applies: it still installs missing mise tools, but upgrades
# nothing.
dotup() {
  nix run "$DOTFILES_DIR#switch" -- --full "$@"
}
