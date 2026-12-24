#!/bin/sh
# What the commit hooks of this repo refuse, in a throwaway repository.
#
#   sh programs/git/test.sh [<hooks directory>]
set -eu
hooks=${1:-$(cd "$(dirname "$0")" && pwd)/hooks}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0

export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=0 GIT_EDITOR=:
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
cat >"$GIT_CONFIG_GLOBAL" <<EOF
[user]
	name = me
	email = 1+me@users.noreply.github.com
[core]
	hooksPath = $hooks
[secrets]
	patterns = SecretCorp
	patterns = @secretcorp\\\\.example
	patterns = ID-[0-9]{4}
EOF
elsewhere() { git -c core.hooksPath=/dev/null "$@"; }
git init -q -b main "$T/r"
cd "$T/r"
echo SecretCorp >old
echo SecretCorp >SecretCorp.old
echo a >a
git add .
elsewhere commit -qm base

try() { # try <refused|accepted> <what> <command>...: run it on a branch at the base commit
    want=$1 what=$2
    shift 2
    git checkout -q -B try main
    if "$@" >"$T/out" 2>&1; then
        got=accepted
    elif grep -q 'commit refused: ' "$T/out"; then
        got=refused
    else
        got="failed: $(cat "$T/out")"
    fi
    if [ "$got" = "$want" ]; then
        echo "ok   $want: $what"
    else
        echo "FAIL $what: expected $want, got $got"
        fails=$((fails + 1))
    fi
    # Whatever a refusal left in progress.
    git cherry-pick --quit
    git revert --quit
    git rebase --quit 2>/dev/null || true
    git reset -q --hard
    git clean -qfd
}
commit() { # commit <file> <line> [<message>] [<git commit option>...]
    printf '%s\n' "$2" >>"$1"
    git add "$1"
    file=$1 text=${3:-msg}
    [ $# -lt 3 ] || shift
    shift 2
    git commit -m "$text" "$@"
}
branch() { # branch <name> <file> <line> [<git commit option>...]: a commit made elsewhere
    git checkout -q -B "$1" main
    printf '%s\n' "$3" >"$2"
    git add "$2"
    branch=$1
    shift 3
    elsewhere commit -qm "$branch" "$@"
}

try accepted "a plain commit" commit f clean
try accepted "a word that only resembles a pattern" commit f 'secretcorp ID-12'
try refused "a string in an added line" commit f 'hi SecretCorp'
try refused "inside a longer word" commit f '~/src/SecretCorp_api'
try refused "an address of a domain" commit f 'mail taro@secretcorp.example'
try refused "a regular expression" commit f 'see ID-1234'
try refused "a file name" commit SecretCorp.md clean
try refused "the message" commit f clean 'fix login for SecretCorp'
try refused "a message line git would take for a comment" commit f clean '#SecretCorp'
try refused "another author" commit f clean msg --author='Taro <taro@private.example>'
try refused "another committer" env GIT_COMMITTER_EMAIL=taro@private.example git commit --allow-empty -m msg

# Taking a string out, or committing beside one, is fine; with an editor, git's comments in
# the message name the removed file and commit -v shows the removed line.
remove() { git rm -q old SecretCorp.old && GIT_EDITOR='sed -i.bak 1s/^/msg/' git commit -v; }
try accepted "removing a string and a file name" remove
try accepted "a change beside a string" commit old clean
try accepted "a change to a file with such a name" commit SecretCorp.old clean
typed() { echo b >a && GIT_EDITOR='sed -i.bak 1s/^/SecretCorp/' git commit -a; }
try refused "a message typed in the editor" typed
git checkout -q -B named main && elsewhere commit -q --allow-empty -m 'for SecretCorp'
amend() { elsewhere commit -q --allow-empty -m 'for SecretCorp' && GIT_EDITOR=$1 git commit --amend --allow-empty; }
try accepted "an amend that takes a string out of the message" amend 'sed -i.bak s/SecretCorp/them/'
try refused "an amend that leaves it in" amend true
try refused "an amend that leaves it in, with --no-verify" \
    sh -c "git -c core.hooksPath=/dev/null commit -q --allow-empty -m 'for SecretCorp' && GIT_EDITOR=true git commit --amend --allow-empty --no-verify"
reword() {
    elsewhere commit -q --allow-empty -m 'for SecretCorp'
    GIT_SEQUENCE_EDITOR='sed -i.bak s/^pick/reword/' GIT_EDITOR=$1 git rebase -q -i --keep-empty HEAD~1
}
try accepted "a reword that takes a string out" reword 'sed -i.bak s/SecretCorp/them/'
try refused "a reword that leaves it in" reword true
try refused "a string in a picked message, with an editor" env GIT_EDITOR=true git cherry-pick --allow-empty -e named

branch clean f clean
branch dirty f 'hi SecretCorp'
branch foreign f clean --author='Taro <taro@private.example>'
branch removal old gone
branch moved b b
try accepted "cherry-pick" git cherry-pick clean
try refused "cherry-pick of a string" git cherry-pick dirty
try refused "cherry-pick of another author" git cherry-pick foreign
as_oneself() { git cherry-pick -n foreign && git commit -m msg; }
try accepted "the same change, committed as oneself" as_oneself
revert() { git merge -q --ff-only removal && git revert --no-edit HEAD; }
try refused "a revert that brings a string back" revert
rebase() { git merge -q --ff-only "$1" && git rebase moved; }
try accepted "rebase" rebase clean
try refused "rebase of a string" rebase dirty
try refused "rebase of another author's commit" rebase foreign
merge() { git merge -q --ff-only moved && git merge --no-edit "$1"; }
try accepted "merge" merge clean
try refused "merge of a string" merge dirty

git config --add secrets.patterns 'a('
try refused "anything, while a pattern is not a valid expression" commit f clean

if [ "$fails" != 0 ]; then echo "$fails failed" && exit 1; fi
echo "all passed"
