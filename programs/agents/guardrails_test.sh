#!/bin/sh
# What each agent is denied, from the evaluated configuration, and the phone's copy of it.
# Needs nix and jq; builds and changes nothing.
#
#   sh programs/agents/guardrails_test.sh
set -eu
cd "$(dirname "$0")/../.."
fails=0
check() { # check <what> <deny list> <jq condition on it>
    if printf '%s' "$2" | jq -e "$3" >/dev/null; then echo "ok   $1"; else echo "FAIL $1" && fails=$((fails + 1)); fi
}

# Both logins stay denied to both agents on a machine that moves the two directories.
moved=$(nix eval --impure --json .#homeConfigurations.x86_64-linux --apply '
  machine:
  let
    c = (machine.extendModules {
      modules = [
        ({ config, ... }: {
          home.preferXdgDirectories = true;
          programs.claude-code.configDir = "${config.xdg.configHome}/claude";
        })
      ];
    }).config;
  in
  {
    home = c.home.homeDirectory;
    claude = c.programs.claude-code.settings.permissions.deny;
    codex = c.programs.codex.settings.permissions.guarded.filesystem;
  }')
for login in .claude/.credentials.json .config/claude/.credentials.json .codex/auth.json .config/codex/auth.json; do
    check "Claude Code may not read ~/$login" "$moved" ".claude | index(\"Read(~/$login)\")"
    check "Codex may not read ~/$login" "$moved" ".home as \$home | .codex[\$home + \"/$login\"] == \"deny\""
done

# Nix does not run on the phone, so its settings carry a copy of the list.
deny=$(nix eval --impure --json .#homeConfigurations.x86_64-linux.config.programs.claude-code.settings.permissions.deny)
phone=programs/termux/claude-settings.json
drift=$(jq -c --argjson deny "$deny" '(.permissions.deny // []) | {missing: ($deny - .), extra: (. - $deny)}' "$phone")
check "$phone denies the same: $drift" "$drift" '. == {missing: [], extra: []}'

[ "$fails" = 0 ]
