# mise manages languages and project-pinnable dev tools.
# Declared tools go to conf.d (read-only); `mise use -g` still writes the mutable
# ~/.config/mise/config.toml, which is not tracked.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin isAarch64;

  # nixpkgs' mise before 2026.12.2 uses Secure Transport on macOS, which stops at TLS 1.2.
  # tuf-repo-cdn.sigstore.dev now requires TLS 1.3, so every aqua: tool with GitHub
  # attestations fails to install (jdx/mise#16409). Until nixpkgs ships the fix, take
  # the official release binary, which uses rustls. The check falls back to nixpkgs'
  # package by itself once it is new enough; delete this block then.
  mise =
    if isDarwin && isAarch64 && lib.versionOlder pkgs.mise.version "2026.12.2" then
      let
        version = "2026.12.7";
        src = pkgs.fetchurl {
          url = "https://github.com/jdx/mise/releases/download/v${version}/mise-v${version}-macos-arm64.tar.gz";
          hash = "sha256-fL0FWCgu8hRgFEteDxKksv3PK8hrlY3YH38qIebbaow=";
        };
      in
      pkgs.runCommand "mise-${version}"
        {
          inherit version;
          meta.mainProgram = "mise";
        }
        ''
          tar xzf ${src}
          mkdir -p $out/share
          mv mise/bin $out/bin
          mv mise/man $out/share/man
        ''
    else
      pkgs.mise;
in
{
  programs.mise = {
    enable = true;
    package = mise;
    mutableSettings = true;
    globalConfig = {
      # A machine that leaves tools to each project's mise.toml sets this to { }.
      tools = lib.mkDefault (
        {
          node = "latest";
          python = "latest";
          uv = "latest";
          go = "latest";
          pnpm = "latest";
          terraform = "latest";
          kubectl = "latest";
          kind = "latest";
          skaffold = "latest";
          golangci-lint = "latest";
          sqlc = "latest";
          buf = "latest";
          task = "latest";
          lefthook = "latest";
          "aqua:golang-migrate/migrate" = "latest";
          "go:golang.org/x/tools/gopls" = "latest";
        }
        // lib.optionalAttrs isDarwin {
          bun = "latest";
          deno = "latest";
          ni = "latest";
          rust = "latest";
          sops = "3.13.3";
        }
      );
      settings = {
        idiomatic_version_file_enable_tools = [ "python" ];
        # Supply chain: ignore versions published in the last week (npm: dependencies too).
        minimum_release_age = "7d";
        # A GitHub token, so mise does not share the anonymous 60-an-hour limit and can
        # fetch an organization's private tools. mise asks for it itself; an exported
        # MISE_GITHUB_TOKEN would reach every installer it runs, npm scripts included.
        # Only for github.com: mise also asks for other GitHub hosts. The account is the
        # current repository's (programs/git), the base one elsewhere; host and account
        # are named, so neither GH_HOST nor gh's active account picks another token.
        github.credential_command = ''[ "$MISE_CREDENTIAL_HOST" = github.com ] && gh auth token -h github.com -u "$(git config github.login)"'';
      };
    };
  };

  # Shims make mise tools visible to shells home-manager sets up (zsh, and bash on Linux),
  # including non-interactive ones. Apps started by launchd (Dock) do not see them.
  home.sessionPath = [ "${config.xdg.dataHome}/mise/shims" ];
}
