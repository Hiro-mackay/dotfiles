#!/bin/sh
# gh, signed in as the account for the repository it acts on: the one named on the
# command line (-R/--repo, a github.com URL, or `gh repo <cmd> owner/name`), else the one
# in GH_REPO, else the current repository. git's settings name it: github.login, which
# ~/.gitconfig.<owner> sets for its owners' repositories (gh-setup) and programs/git for
# the rest. Passed through untouched: local commands such as `gh config`, a token already
# given in GH_TOKEN or GITHUB_TOKEN, a host other than github.com, and GH_NO_AUTO_ACCOUNT
# (set by gh-setup while it switches accounts).
gh=@gh@
# Commands that stay local need no account. Of `gh auth`, only a bare `gh auth token`
# and `gh auth status` follow the repository; managing the accounts themselves
# (login, logout, switch, ...) and any explicit -u or -h pass through.
case "${1:-}" in "" | config | alias | completion | help | version | --version | -h | --help) exec "$gh" "$@" ;; esac
if [ "${1:-}" = auth ]; then
    case "$#:${2:-}" in 2:token | 2:status) ;; *) exec "$gh" "$@" ;; esac
fi
[ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}${GH_NO_AUTO_ACCOUNT:-}" ] || exec "$gh" "$@"
case "${GH_HOST:-github.com}" in github.com) ;; *) exec "$gh" "$@" ;; esac

# owner_of <text>: sets owner if the text has the form of a github.com repository:
# OWNER/REPO, github.com/OWNER/REPO, or an HTTPS or SSH URL.
owner_of() {
    case "$1" in
    https://github.com/* | ssh://git@github.com/* | git@github.com:* | github.com/*) path=${1#*github.com?} ;;
    *) path=$1 ;;
    esac
    case "$path" in */*) ;; *) return 1 ;; esac
    owner=${path%%/*} name=${path#*/}
    name=${name%%[/?#]*}
    case "$owner" in "" | -* | *[!A-Za-z0-9_-]*) return 1 ;; esac
    case "$name" in "" | *[!A-Za-z0-9._-]*) return 1 ;; esac
}

target='' prev=''
for a in "$@"; do
    case "$prev" in -R | --repo) target=$a ;; esac
    # Values of text and template flags are not the repository to act on.
    case "$prev" in -b | --body | -t | --title | --message | -n | --notes | --template)
        prev='' && continue ;;
    esac
    case "$a" in
    --repo=*) target=${a#--repo=} ;;
    -R?*) target=${a#-R} ;;
    https://github.com/*/*) [ -n "$target" ] || [ "${1:-}" = repo ] || target=$a ;;
    esac
    prev=$a
done
# As in gh, GH_REPO stands in for -R, also in aliases (`gh co`) and extensions, but not in
# commands that belong to the account itself, such as `gh gist create`.
case "${1:-}:${2:-}" in
repo:autolink | repo:deploy-key | repo:read-dir | repo:read-file | repo:rename) target=${target:-${GH_REPO:-}} ;;
repo:*)
    # The other `gh repo` commands take the repository as an argument: the first one
    # after <cmd> that looks like one and is not the value of a flag that can look the
    # same (a branch feature/x, a description CI/CD).
    i=0 prev=''
    for a in "$@"; do
        i=$((i + 1))
        p=$prev prev=$a
        [ "$i" -gt 2 ] || continue
        case "$p" in -b | --branch | --default-branch | -d | --description | -h | --homepage | -s | --source | -p | --template) continue ;; esac
        owner_of "$a" && target=$a && break
    done
    ;;
auth:* | gist:* | ssh-key:* | gpg-key:* | org:* | search:* | status:* | project:* | codespace:* | cs:* | \
    extension:* | extensions:* | ext:* | copilot:*) ;;
*) target=${target:-${GH_REPO:-}} ;;
esac

if [ -n "$target" ]; then
    # Another host, or not a repository at all: nothing to choose.
    owner_of "$target" || exec "$gh" "$@"
    # git itself matches the owner against the account conditions, outside any
    # repository so its remotes stay out.
    owner=$(printf '%s' "$owner" | tr '[:upper:]' '[:lower:]')
    account=$(cd / && git -c "remote.gh-target.url=https://github.com/$owner/x" config github.login) ||
        exec "$gh" "$@"
else
    account=$(git config github.login) || exec "$gh" "$@"
fi

case "${1:-}:${2:-}" in
auth:token) exec "$gh" auth token -h github.com -u "$account" ;;
auth:status)
    echo "github.com account for this repository: $account" >&2
    exec "$gh" "$@"
    ;;
esac

# Already the active account: no token to look up.
hosts=${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}/hosts.yml
# Not a `while read ... done <"$hosts"` loop: exec inside it hands gh hosts.yml as its
# stdin, so `--body-file -` would post the token on the next line. Only the user under
# github.com: counts; another host's user of the same name is a different account.
if [ -r "$hosts" ] && awk -v u="    user: $account" '/^[^ ]/ { h = $0 == "github.com:" }
    h && $0 == u { f = 1 } END { exit !f }' "$hosts"; then
    exec "$gh" "$@"
fi
token=$("$gh" auth token -h github.com -u "$account" 2>/dev/null) || {
    echo "gh: not signed in as $account, the account for this repository; run gh-setup" >&2
    exit 1
}
GH_TOKEN=$token exec "$gh" "$@"
