# `nix run .#switch [-- --force | --full | --no-upgrade]`: the single entry point on both
# macOS and Linux (nix/dotup.py). By default it builds the flake it was started from and
# activates it with nh; --full is `dotup`: it pulls $DOTFILES_DIR first, builds that
# working tree, and upgrades Homebrew apps and mise tools afterwards. mise tools are not installed
# by default: install.sh does that after GitHub sign-in, so they can use a token.
# On macOS an unchanged configuration is not activated again; --force (install.sh) always
# activates.
{ pkgs, flake }:
pkgs.writeShellApplication {
  name = "dotfiles-switch";
  runtimeInputs = [ pkgs.nh ];
  text = ''DOTFILES_SOURCE=${flake} exec ${pkgs.python3}/bin/python3 ${./dotup.py} "$@"'';
}
