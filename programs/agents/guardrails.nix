# What Claude Code and Codex must not do, in one list for both: commands they must not
# run, and files (relative to home) they must not read. programs/claude turns it into
# permissions.deny; programs/codex into execpolicy rules and a permission profile.
# The phone has no Nix: copy a change to programs/termux/claude-settings.json (CI compares).
{ config, lib }:
let
  home = config.home.homeDirectory;
  claudeDir = config.programs.claude-code.configDir;
  # home-manager sets CODEX_HOME only when it moves Codex away from ~/.codex.
  codexDir = config.home.sessionVariables.CODEX_HOME or "${home}/.codex";
in
{
  commands = [
    [ "sudo" ]
    [
      "git"
      "reset"
      "--hard"
    ]
    [
      "git"
      "clean"
    ]
    [
      "rm"
      "-rf"
    ]
  ];
  secrets = lib.unique [
    ".ssh"
    ".aws"
    ".gnupg"
    ".kube"
    ".netrc"
    ".npmrc"
    ".docker/config.json"
    ".config/gh/hosts.yml"
    ".config/rclone"
    ".git-credentials"
    ".config/git/credentials"
    ".config/gcloud"
    ".config/sops"
    ".codex/auth.json"
    ".claude/.credentials.json"
    # Where the two logins are on a machine that moves either directory; the defaults
    # above stay listed for a login left behind there.
    "${lib.removePrefix "${home}/" codexDir}/auth.json"
    "${lib.removePrefix "${home}/" claudeDir}/.credentials.json"
  ];
}
