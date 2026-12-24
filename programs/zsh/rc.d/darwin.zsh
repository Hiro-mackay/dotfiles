# =================
#  macOS only (included by programs/zsh/default.nix on macOS)
# =================
alias op="open ."
alias pwdcp='printf %s "$PWD" | pbcopy'
alias cpb="tee >(ghead -c -1 | pbcopy)"
alias em="emacs"

# -----------------
#  clipboard
# -----------------
jc() {
  pbpaste | jq . | pbcopy && pbpaste
}

# -----------------
#  claude sandbox (sbx)
# -----------------
# Run `claude` inside an `sbx` sandbox named after the current directory, so
# re-running from the same dir reuses the same sandbox instead of spawning a
# new one each time. Stops if that name is already bound to a different
# directory. gh and git inside get the GitHub account this repository uses on
# the host. Set $SBX_TEMPLATE to pass a template to `sbx run`.
sbxc() {
  setopt local_options pipe_fail
  local slug
  slug=$(printf '%s' "${PWD:t}" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
  [[ -z $slug ]] && slug="sandbox-$(printf '%s' "$PWD" | cksum | cut -d' ' -f1)"
  local name=claude-${slug[1,56]%%-}

  local bound
  bound=$(sbx ls --json | jq -r --arg n "$name" \
    'first(.. | objects | select(.name? == $n)) | .workspaces[]? // "an unknown directory"') || return
  if [[ -n $bound ]] && ! print -r -- "$bound" | grep -qxF -e "$PWD" -e "${PWD:A}"; then
    print -ru2 "sbxc: '$name' is bound to $bound, not $PWD. Run sbxc there, start another one
here with 'sbx run claude --name <another name>' (without the GitHub token), or delete
that one with 'sbx rm $name' and run sbxc again."
    return 1
  fi

  # GitHub inside the sandbox: its proxy injects a token that a host command
  # returns, run from a temporary directory, so the account git uses here (the
  # one gh-setup ties to this repository's owner) is named in the command now.
  local account
  account=$(git config github.login 2>/dev/null)
  if [[ -n $account ]] && ! sbx secret set github --sandbox "$name" \
    --command "${commands[gh]} auth token -h github.com -u $account" >/dev/null; then
    print -u2 "sbxc: could not give '$name' the GitHub token of $account"
  fi

  local -a cmd=(sbx run claude --name "$name")
  [[ -n $SBX_TEMPLATE ]] && cmd+=(-t "$SBX_TEMPLATE")

  "$cmd[@]" "$@"
}

# -----------------
#  claude remote control
# -----------------
# Start a Remote Control session in the current dir for lid-closed mobile
# use: keep the Mac awake (lid closed too) and pause Power Nap for the
# session. Low Power Mode is left to the global "on battery" setting. Both
# are restored within seconds of claude's end, whatever ends it (Ctrl-C, kill,
# the terminal closing), but not after a hard power loss, so verify when idle
# with:
#   pmset -g | grep -i sleep   # SleepDisabled should be 0
#
# SECURITY: --dangerously-skip-permissions bypasses every approval prompt
# because a lid-closed mobile session cannot answer them. The agent then runs
# with full, unattended permissions. Launch ccgo only from a trusted working
# directory -- never anywhere a destructive command (rm -rf, etc.) or a prompt
# injection could do real damage without anyone watching.
ccgo() (
  zmodload zsh/system
  # A root process left behind restores the settings once claude, which takes over this
  # subshell's process, is gone. By then the terminal may be closed or sudo want the
  # password again.
  sudo sh -c '
    trap "" HUP INT TERM
    pmset -a disablesleep 1   # stay awake lid-closed
    pmset -b powernap 0       # no background wake during the session
    (
      while kill -0 "$1"; do sleep 2; done
      pmset -a disablesleep 0
      pmset -b powernap 1
    ) </dev/null >/dev/null 2>&1 &
  ' sh $sysparams[pid] || exit
  exec claude --remote-control "${PWD:t}" --dangerously-skip-permissions
)
