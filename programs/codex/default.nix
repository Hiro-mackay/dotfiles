# Codex CLI. The declared settings in ./config.toml are merged into ~/.codex/config.toml
# on every switch: keys Codex writes itself (trust, machine paths) are kept, and
# declared keys win.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  guardrails = import ../agents/guardrails.nix { inherit config lib; };
  # Printing the GitHub token is forbidden here only: Claude Code may do it.
  forbidden = guardrails.commands ++ [
    [
      "gh"
      "auth"
      "token"
    ]
  ];
  # ponytail's marketplace manifest names its plugin by git URL at `main`, so Codex clones
  # the latest upstream instead of using the pinned input. "./" is the marketplace root.
  ponytailMarketplace =
    pkgs.runCommand "ponytail-codex-marketplace" { nativeBuildInputs = [ pkgs.jq ]; }
      ''
        cp -r ${inputs.ponytail} $out
        chmod -R u+w $out
        jq '.plugins[].source = "./"' ${inputs.ponytail}/.agents/plugins/marketplace.json \
          > $out/.agents/plugins/marketplace.json
      '';
in
{
  programs.codex = {
    enable = true;
    # A machine that installs Codex some other way sets this to null.
    package = lib.mkDefault inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.codex;
    context = ../agents/AGENTS.md;
    skills =
      # local-diff-review finds the conversation pane by the Claude job id, so it is Claude only.
      lib.mapAttrs (name: _: ../agents/skills + "/${name}") (
        removeAttrs (builtins.readDir ../agents/skills) [ "local-diff-review" ]
      )
      // {
        i-have-adhd = "${inputs.i-have-adhd}/skills/i-have-adhd";
      };
    # Plugin marketplaces come from the flake inputs (pinned, updated with flake.lock)
    # instead of Codex fetching them from git.
    rules.guardrails = lib.concatMapStrings (
      cmd: "prefix_rule(pattern = ${builtins.toJSON cmd}, decision = \"forbidden\")\n"
    ) forbidden;
    settings = lib.recursiveUpdate (builtins.fromTOML (builtins.readFile ./config.toml)) {
      # The workspace sandbox, plus no reads of the guarded files. A machine whose boundary
      # is elsewhere (a container where Codex's own sandbox cannot start) sets another.
      default_permissions = lib.mkDefault "guarded";
      permissions.guarded = {
        extends = ":workspace";
        filesystem = lib.genAttrs (map (path: "${config.home.homeDirectory}/${path}") guardrails.secrets) (
          _: "deny"
        );
      };
      # By store path: Codex.app started from the Dock lacks the profile's PATH.
      mcp_servers.codebase-memory-mcp.command = "${pkgs.codebase-memory-mcp}/bin/codebase-memory-mcp";
      marketplaces = {
        ponytail = {
          source_type = "local";
          source = "${ponytailMarketplace}";
        };
      };
    };
    mutableSettings = true;
  };

  # Declared settings only (no keys Codex writes itself), for other environments such as
  # containers. Matches home-manager's merge input only while plugins, marketplaces and MCP
  # servers are written in `settings` directly above; moving them to the dedicated
  # programs.codex options would make home-manager add keys here that this file misses.
  home.file.".codex/declared/config.toml".source =
    (pkgs.formats.toml { }).generate "codex-declared-config.toml"
      config.programs.codex.settings;
}
