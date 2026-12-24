#!/bin/bash
# The git helpers of rc.d/git.zsh that move, copy or destroy files, run in scratch
# repositories. Needs zsh, git and rsync; changes nothing outside a temporary directory.
#
#   bash programs/zsh/git_test.sh
set -eu
rc=$(cd "$(dirname "$0")" && pwd)/rc.d/git.zsh
T=$(mktemp -d)
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
mkdir "$T/bin" "$T/home"
# The only PATH the helpers get: anything else (gh, say) fails instead of running.
for t in awk basename cat dirname find git grep head realpath rm rsync sed sh uname zsh; do
    ln -s "$(command -v "$t")" "$T/bin/$t"
done
cat >"$T/home/.gitconfig" <<'CONF'
[user]
	name = t
	email = t@example.com
[init]
	defaultBranch = main
[protocol "file"]
	allow = always
CONF
isolated() { env -i PATH="$T/bin" HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$T" "$@"; }
g() { isolated git "$@"; }

fails=0
check() { # check <what> <expected> <actual>
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'" && fails=$((fails + 1)); fi
}
has() { # has <what> <text> <output>
    case "$3" in *"$2"*) echo "ok   $1" ;; *) echo "FAIL $1: no '$2' in: $3" && fails=$((fails + 1)) ;; esac
}
new() { # new: a fresh repository with one commit, as the current directory
    dir=$(mktemp -d "$T/r.XXXXXX")
    mkdir "$dir/repo" && cd "$dir/repo"
    g init -q && mkdir sub && echo one >a && echo one >sub/b && g add . && g commit -qm init
}
run() { # run <answer> <command>: its output, then the directory it ends in and its status
    case "$PWD/" in "$T"/r.*) ;; *) echo "not in a scratch repository: $PWD" >&2 && exit 1 ;; esac
    echo "$1" | isolated TERM=dumb zsh -fc "source '$rc'; $2"'; s=$?; echo; echo "$PWD [$s]"' 2>&1
}
end() { echo "${1##*$'\n'}"; } # end <output>: that last line

# Two branches that end alike share a directory name, but not a worktree.
new; up=${PWD%/repo}
g worktree add -q -b feat/foo ../repo_foo
g branch fix/foo
g worktree add -q -b elsewhere ../other
out=$(run '' 'gwr fix/foo')
check "gwr leaves another branch's worktree" yes "$([ -d ../repo_foo ] && echo yes)"
out=$(run '' 'gws fix/foo')
check "gws does not move to another branch's worktree" "$PWD [1]" "$(end "$out")"
has "gws names the branch in the way" "$up/repo_foo already exists, with 'feat/foo' checked out" "$out"
out=$(run '' 'gwa docs/foo main')
check "gwa does not move to another branch's worktree" "$PWD [1]" "$(end "$out")"
check "gwa makes no branch then" '' "$(g branch --list docs/foo)"
check "gws finds a branch's worktree in any directory" "$up/other [0]" "$(end "$(run '' 'gws elsewhere')")"
run '' 'gwr elsewhere' >/dev/null
check "gwr finds a branch's worktree in any directory" '' "$([ -d ../other ] && echo there)"
check "gwa names the directory after the branch's end" "$up/repo_new [0]" "$(end "$(run '' 'gwa feat/new main')")"
has "gwr refuses the main worktree" 'Cannot remove the main worktree.' "$(run '' 'gwr main')"

[ "$fails" = 0 ] || { echo "$fails failed" && exit 1; }
