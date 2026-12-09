"""PreToolUse hook: the agent never opens a pull request for review.

Denies a Bash command that runs `gh pr create` without --draft, or `gh pr ready`
(except --undo). The reason tells the agent to hand the user the blocked command,
ready to paste after `!`, so a PR is opened only by the user's own hand.

Only the command line is read: a script that calls gh inside itself is not seen.
"""

import json
import shlex
import sys

OPERATORS = {";", "&&", "||", "|", "&", "(", ")", "\n"}


def commands(line):
    """Each simple command in the line, as its list of words."""
    lexer = shlex.shlex(line, posix=True, punctuation_chars=";&|()")
    lexer.whitespace_split = True
    current = []
    for token in lexer:
        if token in OPERATORS or set(token) <= set(";&|()"):
            if current:
                yield current
            current = []
        else:
            current.append(token)
    if current:
        yield current


def gh_pr(words):
    """(subcommand, its arguments) for each `gh pr ...` in the words.

    Looked for anywhere in the words, not only first, so `GH_TOKEN=x gh`, `xargs gh`
    and lines joined by a newline (which shlex reads as a space) are caught too.
    A quoted "gh pr create" is one word and is not matched.
    """
    for i in range(len(words) - 2):
        if words[i].rsplit("/", 1)[-1] == "gh" and words[i + 1] == "pr":
            yield words[i + 2], words[i + 3 :]


def blocked(line):
    try:
        found = [hit for words in commands(line) for hit in gh_pr(words)]
    except ValueError:  # unbalanced quotes: let the shell report it
        return None
    for sub, args in found:
        if sub == "create" and not any(a in ("--draft", "-d", "--draft=true") for a in args):
            return "PR を Open で作るコマンド（`gh pr create` に `--draft` がない）"
        if sub == "ready" and "--undo" not in args:
            return "PR を Ready にするコマンド（`gh pr ready`）"
    return None


def main():
    data = json.load(sys.stdin)
    line = (data.get("tool_input") or {}).get("command") or ""
    what = blocked(line)
    if not what:
        return
    cwd = data.get("cwd")
    paste = f"! cd {shlex.quote(cwd)} && {line}" if cwd else f"! {line}"
    reason = (
        f"{what}は、AI からは流さない。PR を Open にするのはユーザーだけ。"
        "Draft で作るなら `--draft` を付けて流し直す。"
        "Open で作るか Ready にするなら、ユーザーにこのまま貼れる次のコマンドを、"
        "返答の先頭にコードブロックで書いて止まる。書き方を変えてこの検査を避けない。\n\n"
        f"{paste}"
    )
    json.dump(
        {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            }
        },
        sys.stdout,
        ensure_ascii=False,
    )


if __name__ == "__main__":
    main()
