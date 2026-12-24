#!/bin/bash
# The git helpers of rc.d/git.zsh that move, copy or destroy files, run in scratch
# repositories. Needs zsh, git and rsync; changes nothing outside a temporary directory.
#
#   bash programs/zsh/git_test.sh
set -eu
rc=$(cd "$(dirname "$0")" && pwd)/rc.d/git.zsh
T=$(mktemp -d)
T=$(cd "$T" && pwd -P)
trap 'chmod -R u+w "$T"; rm -rf "$T"' EXIT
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
# Stands in for the one thing sudo is used for, and only inside the temporary directory.
cat >"$T/bin/sudo" <<SUDO
#!/bin/sh
case "\$*" in "rm -rf $T/r."*) ;; *) echo "sudo refused: \$*" >&2 && exit 1 ;; esac
echo "sudo \$*"
$(command -v chmod) -R u+w "\$3" && exec "\$@"
SUDO
chmod +x "$T/bin/sudo"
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

# gwr removes what git agrees to remove; the rest takes gwr -f and a y.
worktree() { g worktree add -q -b "$1" "../$1"; } # worktree <name>
left() { ls -d "../$1" 2>/dev/null || true; }     # left <path>: that path, if still there
new; up=${PWD%/repo}
worktree clean
cd ../clean
out=$(run '' gwr)
check "gwr removes the worktree it is in, and leaves it" "$up/repo [0]" "$(end "$out")"
cd ../repo
check "gwr removes a clean worktree" '' "$(left clean)"

worktree dirty; echo new >../dirty/new; echo edit >../dirty/a
out=$(run y 'gwr dirty')
check "gwr keeps uncommitted changes" ../dirty/new "$(left dirty/new)"
has "gwr shows git's reason" 'contains modified or untracked files' "$out"
has "gwr names gwr -f" 'gwr -f dirty' "$out"
out=$(run n 'gwr -f dirty')
has "gwr -f lists an edit" ' M a' "$out"
has "gwr -f lists an untracked file" '?? new' "$out"
check "gwr -f asks first" ../dirty/new "$(left dirty/new)"
run y 'gwr -f dirty' >/dev/null
check "gwr -f removes it" '' "$(left dirty)"

worktree locked; g worktree lock --reason 'on a USB disk' ../locked
for f in '' '-f '; do
    out=$(run y "gwr ${f}locked")
    check "gwr ${f}keeps a locked worktree" ../locked "$(left locked)"
    has "gwr ${f}names the unlock" "locked on a USB disk. To remove it, first run: git worktree unlock $up/locked" "$out"
done

# A directory that cannot be deleted, as Docker leaves them.
echo built/ >.git/info/exclude
worktree docker; mkdir ../docker/built; echo x >../docker/built/x; chmod a-w ../docker/built
out=$(run y 'gwr docker')
has "gwr names gwr -f for files it may not delete" 'gwr -f docker' "$out"
has "gwr leaves that worktree whole" "$up/docker" "$(g worktree list)"
check "gwr does not use sudo" '' "$(echo "$out" | grep '^sudo' || true)"
cd ../docker
out=$(run y 'gwr -f')
cd ../repo
has "gwr -f uses sudo there" "sudo rm -rf $up/docker" "$out"
check "gwr -f then removes it" "$up/repo [0]" "$(left docker)$(end "$out")"
check "git no longer lists it" '' "$(g worktree list | grep docker || true)"

has "gwr -f lists an ignored directory" '!! built/' "$out"

# A rebase or a bisect in progress: the worktree has no branch, but it is still the branch's.
g switch -q -c onto && echo theirs >a && g commit -qam theirs && g switch -q main
worktree rebasing; echo mine >../rebasing/sub/b; g -C ../rebasing commit -qam first
echo mine >../rebasing/a; g -C ../rebasing commit -qam second
g -C ../rebasing rebase -q onto >/dev/null 2>&1 || true
check "the rebase stopped" '' "$(g -C ../rebasing branch --show-current)"
check "gws finds a worktree in a rebase" "$up/rebasing [0]" "$(end "$(run '' 'gws rebasing')")"
run y 'gwr rebasing' >/dev/null
check "gwr keeps a worktree in a rebase" ../rebasing "$(left rebasing)"
echo done >../rebasing/a; g -C ../rebasing add a; g -C ../rebasing commit -qm resolved
has "gwr keeps rebased commits that are on no branch" 'in the middle of a rebase' "$(run y 'gwr rebasing')"
has "gwr -f lists them" 'resolved' "$(run n 'gwr -f rebasing')"
cd ../rebasing
has "gwr without a name asks for one in a rebase" 'no branch is checked out here' "$(run y gwr)"
cd ../repo
worktree bisecting; g -C ../bisecting bisect start -q HEAD onto~1 >/dev/null 2>&1 || true
g -C ../bisecting checkout -q --detach
check "gws finds a worktree in a bisect" "$up/bisecting [0]" "$(end "$(run '' 'gws bisecting')")"

# Changes a rebase put aside (--autostash).
worktree aside; echo mine >../aside/a; g -C ../aside commit -qam aside; echo new >../aside/sub/b
g -C ../aside rebase -q --autostash onto >/dev/null 2>&1 || true
has "gwr -f lists what a rebase stashed" $'stashed by the rebase:\nM\tsub/b' "$(run n 'gwr -f aside')"

# A file named HEAD, and a branch without a commit.
worktree named; echo x >../named/HEAD; g -C ../named add HEAD; g -C ../named commit -qm HEAD
g -C ../named checkout -q --detach; g -C ../named commit -q --allow-empty -m loose
echo refs/heads/named >"$(g -C ../named rev-parse --absolute-git-dir)/BISECT_START"
run y 'gwr named' >/dev/null
check "gwr keeps loose commits beside a file named HEAD" ../named "$(left named)"
has "gwr -f lists them there" loose "$(run n 'gwr -f named')"
g worktree add -q --detach ../unborn; g -C ../unborn switch -q --orphan unborn
run y 'gwr -f unborn' >/dev/null
check "gwr -f removes a branch without a commit" '' "$(left unborn)"

# A worktree inside another one.
worktree around; g worktree add -q -b gone ../around/inner; mv ../around/inner ../moved
run y 'gwr around' >/dev/null
check "gwr minds no worktree that is gone" '' "$(left around)"
worktree outer; echo inner/ >>.git/info/exclude
g worktree add -q -b inner ../outer/inner; echo work >../outer/inner/new
for f in '' '-f '; do
    has "gwr ${f}names the worktree inside" "$up/outer/inner" "$(run y "gwr ${f}outer")"
    check "gwr ${f}keeps the worktree inside" ../outer/inner/new "$(left outer/inner/new)"
done

# Submodules: their unpushed commits exist only inside the worktree.
g init -q ../lib && g -C ../lib commit -q --allow-empty -m lib
g submodule --quiet add "$up/lib" lib && g commit -qm lib
worktree subs; g -C ../subs submodule --quiet update --init
g -C ../subs/lib commit -q --allow-empty -m 'only here'
g -C ../subs/lib checkout -q --detach; g -C ../subs/lib commit -q --allow-empty -m 'only a tag'
g -C ../subs/lib tag t; g -C ../subs/lib checkout -q --detach HEAD~1
g -C ../subs commit -qam bump
echo stashed >../subs/lib/s; g -C ../subs/lib add s; g -C ../subs/lib stash -q
out=$(run y 'gwr subs')
has "gwr shows why git refuses submodules" 'containing submodules cannot be' "$out"
check "gwr keeps the submodule" ../subs/lib "$(left subs/lib)"
echo new >../subs/lib/new
mkdir -p "$(g -C ../subs/lib rev-parse --absolute-git-dir)/lfs/objects"
out=$(run n 'gwr -f subs')
has "gwr -f lists a submodule's changes" "in lib:"$'\n'"?? new" "$out"
has "gwr -f lists its unpushed commit" 'only here' "$out"
has "gwr -f lists a commit only a tag keeps" 'only a tag' "$out"
has "gwr -f lists its stash" 'stash@{0}' "$out"
g -C ../subs submodule --quiet deinit -f lib && rmdir ../subs/lib
has "gwr -f lists the commit after a deinit too" 'only here' "$(run n 'gwr -f subs')"
run y 'gwr -f subs' >/dev/null
check "gwr -f removes a worktree with submodules" '' "$(left subs)"

# A new worktree gets the .env files git does not track, and only those.
new
mkdir 'my app'
echo 'main' | tee .env.shared >'my app/.env.test'
g add . && g commit -qm env
g switch -q -c other; echo 'other' | tee .env.shared >'my app/.env.test'; g commit -qam other; g switch -q main
echo '.env' >.git/info/exclude
echo 'made up' | tee .env >'my app/.env'
out=$(run '' 'gws other')
has "gws copies .env files" 'Copied .env files' "$out"
check "gws copies untracked .env files" 'made up,made up' "$(cat ../repo_other/.env),$(cat '../repo_other/my app/.env')"
check "gws keeps the branch's tracked ones" 'other,other' "$(cat ../repo_other/.env.shared),$(cat '../repo_other/my app/.env.test')"
rm "$T/bin/rsync"; printf '#!/bin/sh\ncat >/dev/null; exit 23\n' >"$T/bin/rsync"; chmod +x "$T/bin/rsync"
out=$(run '' 'gwa feat/failed main')
check "gwa does not claim a copy that failed" '' "$(echo "$out" | grep Copied || true)"
has "gwa says the copy failed" 'could not copy the .env files' "$out"
rm .env 'my app/.env'
check "gwa says nothing without files to copy" '' "$(run '' 'gwa feat/none main' | grep '\.env' || true)"

# greset lists everything it destroys.
new
echo staged >a; echo staged >new; echo staged >gone; g add .; rm gone; echo one >a; echo edit >sub/b
out=$(run n greset)
has "greset lists a staged edit, undone since in the file" ' a ' "$out"
has "greset lists a staged new file" ' new ' "$out"
has "greset lists a staged new file, deleted since" ' gone ' "$out"
has "greset lists an unstaged edit" ' sub/b ' "$out"
check "greset asks first" 'AD gone' "$(g status -s gone)"
run y greset >/dev/null
check "greset resets" '' "$(g status -s)"

# gcd discards everything it lists, in the whole repository, and nothing else.
new
echo staged >a; echo staged >new; g add .; echo edit >sub/b; echo untracked >top; echo untracked >sub/in
echo kept >secret; echo secret >.gitignore; g add .gitignore
cd sub
out=$(run n gcd)
for f in 'M  ../a' 'A  ../new' ' M b' 'remove ../top' 'remove in'; do has "gcd lists '$f'" "$f" "$out"; done
check "gcd asks first" 'untracked' "$(cat in)"
run y gcd >/dev/null
cd ..
check "gcd keeps a file that was ignored, as it did not list it" '?? secret' "$(g status -s)"

[ "$fails" = 0 ] || { echo "$fails failed" && exit 1; }
