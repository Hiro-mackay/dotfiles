# Cookbook

## After installing

Sign in to `claude` and `codex`. On macOS, also allow Hammerspoon under
Accessibility, open Docker Desktop and run `sbx login`, and import
`programs/bettertouchtool/Default.bttpreset` in BetterTouchTool. On Linux, log in again
so the `docker` group applies.

## Update and apply

| To | Run |
|---|---|
| Get the latest config and tools | `dotup` (times every phase; the full output is in `~/.local/state/dotup`) |
| Apply your own edits in `~/.dotfiles` | `nix run ~/.dotfiles#switch`, then `mise install` if you changed tools |
| Run the whole install again | `sh ~/.dotfiles/install.sh` |
| List the shell shortcuts | `cheat` (topics: `git`, `docker`, `fzf`, `nav`, `util`, `dev`) |

Each tool's settings live in `programs/<tool>/`; edit them there and apply. The settings
screen of Claude Code cannot save, because its file comes from this repo.

## GitHub accounts

git and gh use gh's token over HTTPS (SSH URLs are rewritten), so no SSH key is needed.
The base account (`github.login` in `programs/git`) serves every repository.

Add another account with `gh-setup` (install runs it once): give its login, sign in in
the browser, pick the organizations it is for (its own repositories always are), and
press Enter for its GitHub name and noreply email. It writes:

```
~/.gitconfig.accounts    which owners use which other account
~/.gitconfig.<owner>     that account's name, email and login
```

In those owners' repositories, git commits and pushes, and gh runs, as that account;
elsewhere as the base one. `gh auth token` and `gh auth status` follow the same choice.
Check with `git config --show-origin user.email` or `gh api user --jq .login`.

Additional accounts can also be declared in Nix (from another flake, say):
`dotfiles.github.accounts.<login> = { name; email; owners; }` gives the same switch
without `~/.gitconfig.<owner>`. gh still needs that account signed in.

Machine-only git settings go in `~/.gitconfig.accounts`. `~/.gitconfig` is not used: it
would override all of the above, so `git config --global` fails on purpose (the settings
are read-only), and the switch removes an empty `~/.gitconfig` and warns about one with
content.

Limits: a repository with remotes of both kinds takes the other account for all of them,
and a `pushurl` is not looked at.

## SSH hosts

`~/.ssh/config` is yours; nothing here manages it.

```sh
ssh-setup <name> <server>    # e.g. ssh-setup devbox 10.0.0.5
```

It shows the Host block (key `~/.ssh/id_ed25519_<name>`); Enter writes it, `e` edits.
It creates the key if missing and prints the public key. Options: `-u` user, `-p` port,
`-i` key file, `-A` agent forwarding. For a container with sshd on a published port:
`ssh-setup -p 2222 -u dev sandbox 127.0.0.1`.

## Use from another flake

Another flake (another machine, say) can build on this configuration instead of copying
it. It imports `homeModules.default` and sets only what differs:

```nix
home-manager.lib.homeManagerConfiguration {
  pkgs = dotfiles.inputs.nixpkgs.legacyPackages.aarch64-linux;
  modules = [
    dotfiles.homeModules.default
    {
      home.username = "dev";
      home.homeDirectory = "/home/dev";
      dotfiles.github.login = "other-account";  # options.nix lists the rest
      dotfiles.git.user = {                     # that account's identity for commits
        name = "other-account";
        email = "1234567+other-account@users.noreply.github.com";
      };
      programs.nix-index.enable = false;        # values set with lib.mkDefault
    }
  ];
}
```

`options.nix` holds what feeds several settings (the base GitHub account, git identity,
repository root, the vault hooks); single settings a machine may change are set with
`lib.mkDefault`, so a plain assignment overrides them. Keep machine-specific values in
that other flake: this repository is public.

## Sandboxes

`sbxc` runs Claude in an `sbx` sandbox named after the current directory and hands it
the GitHub token of the account this repository uses. It stops if that name belongs to
another directory's sandbox. Set `$SBX_TEMPLATE` to pass a template.

## Vault

Claude Code's hooks copy conversations and memory into the vault's `.depth/`
(`programs/claude/vault-capture.py`). Conversations sync through object storage, not
git. Once per device:

1. On each personal device, in `rclone config`, create an S3 remote for the Cloudflare R2
   bucket, then a crypt remote named `vault-depth` on top of it. Use the same crypt
   passwords on every device.
2. On the work Mac, instead: `mkdir -p ~/.config/vault && touch ~/.config/vault/work`.
   Its conversations and memory stay there, and the daily agents do not run there.

Each device writes only files named after its host; set `VAULT_HOST` if two hosts
share a name. Problems show at the next session start.

## Pinned versions

Every Monday CI updates `flake.lock`; the update waits a week on the
`flake-update/pending` branch before reaching `main` (delete the branch to skip it).
The Claude Code and Codex plugins are left out: read an update's diff, then run
`nix flake update <name>` (names in `flake.nix`); the waiting update keeps them. Any other
input changed on `main` while an update waits makes the next Monday's run drop that update
and start a new one.

mise on macOS is pinned by hand in `programs/mise` (the official release binary) until
nixpkgs ships 2026.12.2 or later; the weekly update does not move it. Once nixpkgs is new
enough, the configuration uses nixpkgs' mise again; then delete the pin.
