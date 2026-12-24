# -----------------
#  Git: basic
# -----------------
alias ga="git add"
alias gaa="git add ."
alias gc="git commit"
alias gcm="git commit -m"
alias gs="git status"
alias gcamend="git commit --amend --no-edit"
alias push="git push"
alias pushf="git push --force-with-lease"
alias pull="git pull"
alias pullff="git pull --ff-only"
alias fetch="git fetch --prune"

# -----------------
#  Git: diff
# -----------------
alias gd="git diff"
alias gds="git diff --staged"
alias gdw="git diff --word-diff"

# -----------------
#  Git: stash
# -----------------
alias gst="git stash"
alias gstp="git stash pop"
alias gstl="git stash list"
alias gsts="git stash show -p"

# -----------------
#  Git: log
# -----------------
# graph
alias gl="git log --graph --oneline --decorate --all"
alias gll="git log --graph --pretty=format:'%C(auto)%h%d %s %C(dim)(%ar) <%an>%C(reset)' --all"
# filter
alias glme='git log --oneline --author="$(git config user.name)"'
alias glf="git log --oneline --follow --"
alias glt="git log --oneline --since='midnight'"
alias today='git log --oneline --since="midnight" --author="$(git config user.name)" --all'
gln() { git log --oneline --graph -"${1:-10}"; }
# diff
alias gls="git log --oneline --stat"
alias glnum="git log --oneline --shortstat"
# search
glg() { git log --oneline --grep="$1"; }
glS() { git log --oneline -S "$1"; }
# fzf interactive
glz() {
  git log --oneline --graph --all --color=always |
    fzf --ansi --no-sort --reverse --preview \
      'echo {} | grep -o "[a-f0-9]\{7,\}" | head -1 | xargs git show --color=always' |
    grep -o "[a-f0-9]\{7,\}" | head -1
}

# -----------------
#  Git: branch & switch
# -----------------
alias gco="git switch"
alias gcb="git switch -c"
alias gcom="git switch main"
alias gb="git branch"
alias gbm="git branch -m"
gbclean() {
  git fetch -p

  local default_branch ref
  if ref=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null); then
    default_branch=${ref#refs/remotes/origin/}
  else
    default_branch=main
  fi

  local gone_branches
  # git cannot delete a branch checked out in a worktree, this one included.
  gone_branches=$(git for-each-ref refs/heads \
    --format='%(upstream:track)%09%(worktreepath)%09%(refname:lstrip=2)' |
    awk -F '\t' '$1 == "[gone]" {
      if ($2 != "") print "skipped (checked out): " $3 > "/dev/stderr"
      else print $3
    }')
  if [[ -z "$gone_branches" ]]; then
    echo "nothing to delete"
    return 0
  fi

  local merged_prs
  merged_prs=$(gh pr list --state merged --limit 200 \
    --json headRefName,headRefOid --jq '.[] | "\(.headRefName) \(.headRefOid)"')

  # A for loop, not `while read ... <<<`: the prompt below must read the terminal.
  # A merged PR counts only when its head is this branch's tip, not just its name.
  local branch reply unmerged
  for branch in ${(f)gone_branches}; do
    if git branch -d -q "$branch" 2>/dev/null; then
      echo "deleted: $branch"
      continue
    fi

    if grep -Fxq "$branch $(git rev-parse "refs/heads/$branch")" <<< "$merged_prs"; then
      git branch -D -q "$branch" && echo "deleted (merged via PR): $branch"
      continue
    fi

    if ! unmerged=$(git log --oneline --no-decorate "origin/$default_branch..refs/heads/$branch" 2>/dev/null); then
      echo "skipped (no origin/$default_branch to compare with): $branch" >&2
      continue
    fi
    # All in origin, though git branch -d (which compares with HEAD) refused it.
    if [[ -z "$unmerged" ]]; then
      git branch -D -q "$branch" && echo "deleted (in origin/$default_branch): $branch"
      continue
    fi
    echo ""
    echo "── $branch has unmerged commits:"
    head -10 <<< "$unmerged"
    read "reply?delete? [y/N/s=skip all remaining] "
    case "$reply" in
      y|Y) git branch -D -q "$branch" && echo "deleted (forced): $branch" ;;
      s|S) echo "aborted"; return 0 ;;
      *)   echo "skipped: $branch" ;;
    esac
  done
}

gfb() {
  local branch
  branch=$(git branch --all --format='%(refname:short)' |
    fzf --height=40% --reverse --preview 'git log --oneline -10 {}') || return
  git switch "${branch#origin/}"
}

# -----------------
#  Git: restore (with safety)
# -----------------
alias gca="git restore ."

gcd() {
  echo "Will discard ALL uncommitted changes and untracked files:"
  git status -s --untracked-files=no
  echo ""
  echo "Untracked files to be removed:"
  git clean -nd :/
  echo ""
  read "reply?Proceed? [y/N] "
  # Clean first: the reset can bring back an older .gitignore, and with it untracked
  # files the list above did not show.
  [[ "$reply" =~ ^[Yy]$ ]] && git clean -df :/ && git reset --hard HEAD
}

greset() {
  echo "Will hard reset to HEAD, losing staged changes:"
  git diff --stat --staged
  echo ""
  echo "and unstaged changes:"
  git diff --stat
  echo ""
  read "reply?Proceed? [y/N] "
  [[ "$reply" =~ ^[Yy]$ ]] && git reset --hard HEAD
}

alias gundo="git reset --soft HEAD^"

# -----------------
#  Git: remote
# -----------------
alias gurl="git remote -v"
alias gseturl="git remote set-url origin"
alias gaddurl="git remote add origin"
alias ghopen='gh repo view --web'

gcreate() {
  if [[ "$1" == "-h" || "$1" == "--help" || -z "$1" ]]; then
    cat <<'USAGE'
Usage: gcreate [--private|--public] [--template <repo|owner/repo>] <repo-name>

Creates a GitHub repo, clones it via ghq, and cd's into it.

Options:
  --public        public repo (default)
  --private       private repo
  --template r    use own template (Hiro-mackay/r)
  --template o/r  use someone else's template (o/r)

Examples:
  gcreate my-app                          empty public repo
  gcreate --private secret-stuff          empty private repo
  gcreate --template ai-bootstrap myapp   from own template
  gcreate --template foo/bar myapp        from another's template
USAGE
    [[ -z "$1" ]] && return 1
    return 0
  fi

  local visibility="--public"
  local repo_name=""
  local template_repo=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --private)    visibility="--private" ;;
      --public)     visibility="--public" ;;
      --template)
        if [[ -z "$2" || "$2" == --* ]]; then
          echo "gcreate: --template requires a value. Run 'gcreate -h' for usage." >&2
          return 1
        fi
        template_repo="$2"; shift ;;
      *)            repo_name="$1" ;;
    esac
    shift
  done

  if [[ -z "$repo_name" ]]; then
    echo "gcreate: missing <repo-name>. Run 'gcreate -h' for usage." >&2
    return 1
  fi

  if ! gh auth status &>/dev/null; then
    echo "gh is not authenticated. Run: gh auth login"
    return 1
  fi

  local gh_user
  gh_user=$(gh api user --jq '.login') || return 1

  # 1. Create remote repository
  local gh_args=("$repo_name" "$visibility")
  if [[ -n "$template_repo" ]]; then
    # repo name only -> resolve to own account
    [[ "$template_repo" != */* ]] && template_repo="${gh_user}/${template_repo}"
    gh_args+=(--template "$template_repo")
  fi
  gh repo create "${gh_args[@]}" || return 1

  # 2. Clone to ghq-managed path
  ghq get -p "${gh_user}/${repo_name}" || return 1

  # 3. Move into the repo
  local repo_path="$(ghq root)/github.com/${gh_user}/${repo_name}"
  cd "$repo_path" || return 1

  echo "----------------------------------------"
  echo "Created: $repo_path"
  echo "Remote:  $(git remote get-url origin)"
  [[ -n "$template_repo" ]] && echo "Template: $template_repo"
  echo "----------------------------------------"
}

# -----------------
#  Git: rebase
# -----------------
rebase() {
  local current_branch=$(git branch --show-current)
  local target="${1:-main}"

  if [[ "$current_branch" == "$target" ]]; then
    echo "Already on $target. Nothing to rebase."
    return 1
  fi

  git fetch origin -p || return 1
  git rebase "origin/$target" || return 1
}

# -----------------
#  Git: worktree
# -----------------
_gwt_main_path() {
  local main_path
  main_path=$(git worktree list --porcelain 2>/dev/null |
    awk '/^worktree / {print substr($0, 10); exit}')
  if [[ -z "$main_path" ]]; then
    echo "Not in a git repository." >&2
    return 1
  fi
  echo "$main_path"
}

_gwt_remote_ref() { git for-each-ref --format='%(refname)' "refs/remotes/*/${1}" 2>/dev/null | head -1 }

# Name of origin's default branch (e.g. main), falling back to "main".
_gwt_default_branch() {
  local ref
  if ref=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null); then
    printf '%s\n' "${ref#refs/remotes/origin/}"
  else
    printf 'main\n'
  fi
}

# Path of the worktree that has the branch checked out; nothing if there is none.
_gwt_path_of() {
  local found dir git_dir name
  found=$(git worktree list --porcelain 2>/dev/null | awk -v ref="branch refs/heads/$1" '
    /^worktree / { path = substr($0, 10) }
    $0 == ref    { print path; exit }')
  if [[ -n "$found" ]]; then
    print -r -- "$found"
    return
  fi
  # During a rebase or a bisect the worktree has no branch; git notes there which it was.
  git worktree list --porcelain 2>/dev/null | awk '
    /^worktree / { path = substr($0, 10) }
    /^detached$/ { print path }' | while IFS= read -r dir; do
    git_dir=$(git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null) || continue
    for name in "$git_dir"/{rebase-merge/head-name,rebase-apply/head-name,BISECT_START}(N); do
      if [[ "${$(<"$name")#refs/heads/}" == "$1" ]]; then
        print -r -- "$dir"
        return
      fi
    done
  done
}

_gwt_open() {
  local full_branch="${1%/}"
  local start_point="${2%/}"
  local main_path
  main_path=$(_gwt_main_path) || return 1
  local base=$(basename "$main_path")
  local suffix="${full_branch##*/}"
  local worktree_path="$(dirname "$main_path")/${base}_${suffix}"

  local existing=$(_gwt_path_of "$full_branch")
  if [[ -d "$existing" ]]; then
    echo "Worktree already exists. Moving there..."
    cd "$existing"
    return 0
  fi
  # Branches that end alike (feat/foo, fix/foo) get the same directory name.
  if [[ -e "$worktree_path" ]]; then
    local other=$(git -C "$worktree_path" branch --show-current 2>/dev/null)
    echo "error: $worktree_path already exists${other:+, with '$other' checked out}" >&2
    return 1
  fi
  git worktree prune 2>/dev/null
  echo "Creating worktree at $worktree_path ..."
  if git show-ref --verify --quiet "refs/heads/$full_branch"; then
    echo "Linking existing branch '$full_branch'..."
    git worktree add "$worktree_path" "$full_branch"
  else
    if [[ -n "$start_point" ]]; then
      echo "Creating branch '$full_branch' tracking '$start_point'..."
      git worktree add -b "$full_branch" "$worktree_path" "$start_point"
    else
      echo "Creating new branch '$full_branch'..."
      git worktree add -b "$full_branch" "$worktree_path"
    fi
  fi

  if [[ $? -ne 0 ]]; then
    echo "Failed to create worktree."
    return 1
  fi

  cd "$worktree_path"

  local -a env_files tracked
  env_files=(${(f)"$(cd "$main_path" && find . -name '.env*' ! -name '*.sample' ! -name '*.example' -type f 2>/dev/null)"})
  # A tracked file is already here, in the branch's own version.
  tracked=(./${(0)^"$(git ls-files -z)"})
  env_files=(${env_files:|tracked})
  if (( $#env_files )); then
    if print -rl -- $env_files | rsync -a --files-from=- "$main_path/" "./"; then
      echo "Copied .env files from main worktree"
    else
      echo "error: could not copy the .env files from $main_path" >&2
    fi
  fi

  printf '%s\nMoved to: %s\nBranch: %s\n%s\n' \
    "----------------------------------------" "$PWD" "$(git branch --show-current)" "----------------------------------------"
}

gwa() {
  local full_branch="${1%/}"
  [[ -z "$full_branch" ]] && { echo "Usage: gwa <new-branch-name> [start-point]"; return 1; }
  local start_point="${2%/}"
  git show-ref --verify --quiet "refs/heads/$full_branch" &&
    { echo "error: local branch already exists: $full_branch" >&2; return 1; }
  [[ -n "$(_gwt_remote_ref "$full_branch")" ]] &&
    { echo "error: remote branch already exists: $full_branch" >&2; return 1; }
  if git remote get-url origin >/dev/null 2>&1; then
    if git ls-remote --exit-code origin "refs/heads/$full_branch" >/dev/null 2>&1; then
      echo "error: origin branch already exists: $full_branch" >&2; return 1
    elif [[ $? -ne 2 ]]; then
      echo "error: cannot verify origin branch: $full_branch" >&2; return 1
    fi
  fi
  # Default base = freshest origin default branch, so a worktree never forks from a
  # stale local main (which later collides on merge). Pass an explicit start-point as
  # $2 to branch from something else (e.g. stacking on another branch).
  if [[ -z "$start_point" ]] && git remote get-url origin >/dev/null 2>&1; then
    local def; def=$(_gwt_default_branch)
    echo "Fetching origin/$def ..."
    git fetch origin "$def" || { echo "error: git fetch origin $def failed" >&2; return 1; }
    start_point="origin/$def"
  fi
  _gwt_open "$full_branch" "$start_point"
}

# gwi <issue#> [--codex] — open a worktree for a GitHub issue and drop into /impl in it.
# Sibling of gwa/gwr: resolves <type>/<slug>-<issue#> from the issue (type from a
# conventional-commit label, slug from the title), creates the worktree (gwa),
# assigns ports, then launches Claude Code (default) or Codex (--codex) already
# running /impl. Collapses the issue->next->impl handoff into one command. To
# resume an existing worktree, just cd there and run: ccode "/impl <n>".
gwi() {
  emulate -L zsh
  local n=${1#\#}
  [[ $n == <-> ]] || { echo "usage: gwi <issue#> [--codex]"; return 1; }

  local json type slug branch
  json=$(gh issue view "$n" --json title,labels) || return 1
  type=$(jq -r '.labels[].name' <<<"$json" | grep -m1 -E '^(feat|fix|refactor|chore|docs|test|perf)$')
  : ${type:=chore}
  slug=$(jq -r '.title' <<<"$json" | tr '[:upper:]' '[:lower:]' \
         | sed -E 's/[^a-z0-9]+/-/g; s/(^-|-$)//g' | cut -d- -f1-4)
  branch="$type/$slug-$n"

  echo "→ $branch"
  gwa "$branch" || return 1
  task worktree:init || return 1

  if [[ "$2" == "--codex" ]]; then
    codex --dangerously-bypass-approvals-and-sandbox "/impl $n"
  else
    claude --permission-mode bypassPermissions "/impl $n"
  fi
}

# What removing a worktree destroys: uncommitted and ignored files, commits on no branch,
# and what exists only in its submodules, whose repositories git keeps inside the
# worktree's own git directory (also after `git submodule deinit`, hence the search there).
_gwt_losses() {
  local target="$1" repo commits
  git -C "$target" status --short --ignored || return 1
  if ! git -C "$target" symbolic-ref -q HEAD >/dev/null; then # a rebase or a bisect
    commits=$(git -C "$target" log --oneline HEAD --glob='refs/rewritten/*' \
      --not --branches --tags --remotes --) || return 1
  fi
  [[ -z "$commits" ]] || printf 'on no branch:\n%s\n' "$commits"
  git -C "$target" submodule --quiet foreach --recursive '
    changes=$(git status --short --ignored) || exit 1
    [ -z "$changes" ] || printf "in %s:\n%s\n" "$displaypath" "$changes"' || return 1

  local git_dir=$(git -C "$target" rev-parse --absolute-git-dir) autostash
  for autostash in "$git_dir"/rebase-{merge,apply}/autostash(N); do
    echo "stashed by the rebase:"
    git -C "$target" stash show --name-status "$(<"$autostash")" || return 1
  done
  for repo in "$git_dir"/modules/**/objects(N/:h); do
    [[ -f "$repo/HEAD" ]] || continue # git-lfs keeps an objects directory of its own
    commits=$(git --git-dir="$repo" log --oneline HEAD --branches --tags --not --remotes -- &&
      git --git-dir="$repo" stash list) || return 1
    [[ -z "$commits" ]] || printf 'on no remote, in %s:\n%s\n' "${repo#$git_dir/modules/}" "$commits"
  done
}

# gwr [-f] [branch] — remove a worktree. When git refuses, gwr stops; gwr -f shows
# what would be lost, asks, and removes it anyway.
gwr() {
  local force
  [[ "$1" == "-f" ]] && { force=1; shift; }
  local branch="${1:-$(git branch --show-current)}"

  local main_path
  main_path=$(_gwt_main_path) || return 1
  if [[ -z "$branch" ]]; then
    echo "error: no branch is checked out here (a rebase, say). Usage: gwr [-f] <branch>" >&2
    return 1
  fi
  local target=$(_gwt_path_of "$branch")

  if [[ "$target" == "$main_path" ]]; then
    echo "Cannot remove the main worktree."
    return 1
  fi
  local locked=$(git worktree list --porcelain | awk -v entry="worktree $target" '
    /^worktree /      { here = ($0 == entry) }
    here && /^locked/ { print }')
  if [[ -n "$locked" ]]; then
    echo "error: '$branch' is $locked. To remove it, first run: git worktree unlock ${(q)target}" >&2
    return 1
  fi
  if [[ ! -d "$target" ]]; then
    git worktree prune 2>/dev/null
    echo "Worktree for '$branch' is already clean."
    return 0
  fi

  # git deletes a worktree inside this one too, even a locked one with uncommitted files.
  local -a nested=(${(M)${(f)"$(git worktree list --porcelain)"}:#"worktree $target/"*})
  nested=(${^nested#worktree }(N/))
  if (( $#nested )); then
    printf 'error: other worktrees are inside %s. Remove them first:\n' "$target" >&2
    print -rl -- $nested >&2
    return 1
  fi

  # Look for directories git may not delete first: it would stop at one with half the
  # files gone and the worktree already off its list.
  local dir undeletable
  for dir in "$target" "$target"/**/*(ND/); do
    [[ -w "$dir" ]] || { undeletable="$dir"; break; }
  done

  if [[ -n "$force" ]]; then
    local losses reply
    if ! losses=$(_gwt_losses "$target"); then
      echo "error: cannot tell what removing '$branch' would lose; not removing it" >&2
      return 1
    fi
    echo "Will remove $target and lose:"
    print -r -- "${losses:-(no uncommitted, ignored or unpushed work)}"
    echo ""
    read "reply?Proceed? [y/N] "
    [[ "$reply" =~ ^[Yy]$ ]] || return 1
    if [[ -n "$undeletable" ]]; then
      echo "Directory contains files owned by another user (e.g. Docker). Using sudo..."
      if ! sudo rm -rf "$target"; then
        echo "error: failed to remove $target" >&2
        return 1
      fi
    fi
    git -C "$main_path" worktree remove --force "$target" || return 1
  elif [[ -n "$undeletable" ]]; then
    echo "error: no permission to delete $undeletable (e.g. made by Docker). To remove it with sudo: gwr -f $branch" >&2
    return 1
  elif ! git -C "$target" symbolic-ref -q HEAD >/dev/null; then
    echo "error: '$branch' is in the middle of a rebase or a bisect." >&2
    echo "To see what would be lost and remove it anyway: gwr -f $branch" >&2
    return 1
  elif ! git -C "$main_path" worktree remove "$target"; then
    git -C "$target" status --short >&2
    echo "To see what would be lost and remove it anyway: gwr -f $branch" >&2
    return 1
  fi

  [[ -d "$PWD" ]] || cd "$main_path"
  echo "Removed: $branch"
  echo "Current directory: $PWD"
}

_gws_worktree_candidates() {
  git worktree list --porcelain 2>/dev/null | awk '
    /^worktree / {
      if (path != "") {
        n = split(path, a, "/")
        printf "%-30s %-25s %s\tcd\t%s\t\n", branch, a[n], path, path
      }
      path = substr($0, 10)
      branch = "(unknown)"
    }
    /^branch refs\/heads\// { branch = substr($0, 19) }
    /^detached$/            { branch = "(detached)" }
    /^bare$/                { branch = "(bare)" }
    END {
      if (path != "") {
        n = split(path, a, "/")
        printf "%-30s %-25s %s\tcd\t%s\t\n", branch, a[n], path, path
      }
    }
  '
}

_gws_worktree_branches() {
  git worktree list --porcelain 2>/dev/null |
    awk '/^branch / {sub(/^branch refs\/heads\//, ""); print}'
}

_gws_branch_candidates() {
  local existing="$1"
  {
    print -r -- "$existing" | awk 'NF { printf "E\t%s\n", $0 }'
    git branch --format='%(refname:short)' | awk 'NF { printf "L\t%s\n", $0 }'
    git for-each-ref --format='%(refname)' refs/remotes/ |
      awk '
        /^refs\/remotes\/[^\/]+\/HEAD$/ { next }
        /^refs\/remotes\// {
          s = substr($0, 14)
          b = s
          sub(/^[^\/]+\//, "", b)
          printf "R\t%s\t%s\n", b, s
        }
      '
  } | awk -F '\t' '
    $1 == "E" { existing[$2] = 1; next }
    $1 == "L" && !($2 in source) { order[++n] = $2; source[$2] = ""; next }
    $1 == "R" && !($2 in source) { order[++n] = $2; source[$2] = $3; next }
    END {
      for (i = 1; i <= n; i++) {
        branch = order[i]
        if (branch == "" || existing[branch]) continue
        start = source[branch]
        label = start == "" ? "(local branch)" : start
        printf "%-30s %-25s\tcreate\t%s\t%s\n", branch, label, branch, start
      }
    }
  '
}

_gws_fetch_start_point() {
  local branch="$1"
  local start_point="$2"
  [[ -z "$start_point" ]] && return 0
  git show-ref --verify --quiet "refs/remotes/$start_point" && return 0

  if [[ "$start_point" != origin/* ]]; then
    echo "error: missing remote ref '$start_point'. Run git fetch and retry." >&2
    return 1
  fi

  print -n "gws: fetching $start_point... " >&2
  if git fetch origin "refs/heads/${branch}:refs/remotes/${start_point}" 2>/dev/null; then
    print "done" >&2
    return 0
  fi

  print "failed" >&2
  return 1
}

_gws_open_branch() {
  local branch="${1%/}"
  local start_point
  [[ -z "$branch" ]] && return 1

  if git show-ref --verify --quiet "refs/heads/$branch"; then
    _gwt_open "$branch"; return $?
  fi

  start_point=$(_gwt_remote_ref "$branch")
  start_point="${start_point#refs/remotes/}"
  [[ -z "$start_point" ]] && start_point="origin/$branch"

  _gws_fetch_start_point "$branch" "$start_point" || return 1
  _gwt_open "$branch" "$start_point"
}

gws() {
  _gwt_main_path >/dev/null || return 1
  local existing candidates selected label action arg start_point
  if [[ -n "$1" ]]; then
    _gws_open_branch "$1"
    return $?
  fi

  existing=$(_gws_worktree_branches)
  candidates=$(_gws_worktree_candidates)
  candidates+=$'\n'$(_gws_branch_candidates "$existing")

  selected=$(print -r -- "$candidates" |
    fzf --prompt="worktree> " --delimiter=$'\t' --with-nth=1) || return 0

  IFS=$'\t' read -r label action arg start_point <<< "$selected"
  if [[ "$action" == "cd" ]]; then
    cd "$arg" || return 1
    echo "$(basename "$PWD") [$(git branch --show-current)]"
    return 0
  fi

  _gws_fetch_start_point "$arg" "$start_point" || return 1
  _gwt_open "$arg" "$start_point"
}
