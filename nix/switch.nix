# `nix run .#switch [-- --force | --full | --no-upgrade]`: the single entry point on both
# macOS and Linux (nix/dotup.py). By default it builds the configuration from
# $DOTFILES_DIR (the working tree, so the edits being applied are the ones the user is
# looking at) and activates it with nh; --full is `dotup`: it also pulls the repository
# first and upgrades Homebrew apps and mise tools afterwards. mise tools are not installed
# by default: install.sh does that after GitHub sign-in, so they can use a token.
# On macOS an unchanged configuration is not activated again; --force (install.sh) always
# activates.
{ pkgs }:
pkgs.writeShellApplication {
  name = "dotfiles-switch";
  runtimeInputs = [ pkgs.nh ];
  text = ''exec ${pkgs.python3}/bin/python3 ${./dotup.py} "$@"'';
}
