"""Behavior of the functions and aliases in programs/zsh/rc.d, with fake commands where the
real ones would reach out or change the machine. Needs python3, zsh and jq; changes nothing
outside a temporary directory.

  python3 programs/zsh/rc_test.py
"""

import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

RC = Path(__file__).resolve().parent / "rc.d"


class Shell(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="rc-test.")).resolve()
        self.addCleanup(shutil.rmtree, self.dir)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        self.env = {"HOME": str(self.dir), "TMPDIR": str(self.dir), "PATH": str(self.bin), "TERM": "xterm",
                    "LC_ALL": "C.UTF-8"}
        self.tools("sh", "zsh")

    def tools(self, *names):
        for name in names:
            if not (self.bin / name).exists():
                (self.bin / name).symlink_to(shutil.which(name))

    def fake(self, name, body):
        path = self.bin / name
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(0o755)

    def zsh(self, file, code, cwd=None):
        return subprocess.run(["zsh", "-fc", f"source {RC}/{file}.zsh\n{code}"], env=self.env, cwd=cwd or self.dir,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


class Sbxc(Shell):
    def sbxc(self, cwd, sandboxes):
        """The sbx commands sbxc runs in cwd besides listing the sandboxes, and its result"""
        self.tools("awk", "cat", "grep", "jq", "sed", "tr")
        (self.dir / "sandboxes").write_text(json.dumps(sandboxes))
        self.fake("git", "echo me")
        self.fake("gh", "exit 1")
        self.fake("sbx", f"""case $1 in
ls) cat {self.dir}/sandboxes ;;
*) echo "$1" >>{self.dir}/sbx ;;
esac""")
        cwd.mkdir(parents=True, exist_ok=True)
        result = self.zsh("darwin", "sbxc", cwd)
        log = self.dir / "sbx"
        return log.read_text().split() if log.exists() else [], result

    def test_leaves_the_sandbox_of_another_directory_alone(self):
        other = {"name": "claude-api", "workspaces": [str(self.dir / "work/api")]}
        ran, result = self.sbxc(self.dir / "me/api", [other])
        self.assertEqual(ran, [], result.stdout)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(self.dir / "work/api"), result.stdout)

    def test_runs_the_sandbox_of_this_directory(self):
        cwd = self.dir / "my work/api"
        ran, result = self.sbxc(cwd, [{"name": "claude-api", "workspaces": [str(cwd)]}])
        self.assertEqual(ran, ["secret", "run"], result.stdout)

    def test_starts_a_new_sandbox(self):
        # sbx before 0.48 lists them under "sandboxes".
        ran, result = self.sbxc(self.dir / "api", {"sandboxes": []})
        self.assertEqual(ran, ["secret", "run"], result.stdout)


class Cget(Shell):
    def cget(self, option, content_type, body):
        self.tools("cat", "grep", "jq", "mktemp", "rm", "wc")
        (self.dir / "body").write_text(body)
        self.fake("curl", f"""while [ $# -gt 0 ]; do
[ "$1" != -D ] || printf 'HTTP/2 200\r\ncontent-type: {content_type}\r\n\r\n' >"$2"
shift
done
cat {self.dir}/body""")
        return self.zsh("functions", f"cget {option} https://example.com/x").stdout

    def test_shows_json_with_an_escaped_newline(self):
        body = json.dumps({"body": "line 1\nline 2"})
        headers, _, shown = self.cget("-i", "application/json", body).partition("{")
        self.assertIn("HTTP/2 200", headers)
        self.assertEqual(json.loads("{" + shown), json.loads(body))

    def test_shows_only_the_body(self):
        self.assertEqual(self.cget("-b", "application/json", '{"a": 1}'), '{\n  "a": 1\n}\n')
        self.assertEqual(self.cget("-b", "text/plain", "a\\tb"), "a\\tb\n")


if __name__ == "__main__":
    unittest.main()
