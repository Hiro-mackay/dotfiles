# -----------------
#  basic
# -----------------
alias ls="eza --group-directories-first --icons=auto"
alias l="ls"
alias la="ls -a"
alias ll="ls -l"
alias lla="ls -la"
alias lt="ls --tree -a"
alias lt1="ls --tree --level=1 -a"
alias lt2="ls --tree --level=2 -a"
alias lt3="ls --tree --level=3 -a"
alias cat="bat"
alias c="clear"
alias e="exit"
alias howlong='fc -lDt "%Y-%m-%d %H:%M:%S" -1'

# -----------------
#  Claude
# -----------------
alias ccode="claude --permission-mode auto"
alias ccconf="cd $DOTFILES_DIR/programs/claude"
alias vsync='python3 "$(ghq root)/github.com/Hiro-mackay/vault/.claude/scripts/sync.py"'

# -----------------
#  Codex
# -----------------
alias cx="codex"
alias cxconf="cd $DOTFILES_DIR/programs/codex"

# -----------------
#  lazygit
# -----------------
alias lg="lazygit"

# -----------------
#  zsh config
# -----------------
alias sozsh="source $ZDOTDIR/.zshrc"

# -----------------
#  directory navigation
# -----------------
alias dl="cd ~/Downloads"
alias dt="cd ~/Desktop"
alias doc="cd ~/Documents"
alias repo='cd "$(ghq root)/github.com"'
alias mackay='cd "$(ghq root)/github.com/Hiro-mackay"'
g() {
  local root repo
  root=$(ghq root) || return
  # fzf puts quotes of its own around {}, so it stays outside any here.
  repo=$(ghq list | fzf --preview "git -C ${(qq)root}/{} log --oneline -10 2>/dev/null") || return
  cd "${root}/${repo}"
}
alias dotconf="cd $XDG_CONFIG_HOME"
alias dotfiles="cd $DOTFILES_DIR"
