"""Behavior of the scripts in programs/herdr/bin, with fake herdr and claude commands. Needs
python3, bash, jq and git; changes nothing outside a temporary directory.

  python3 programs/herdr/bin_test.py
"""

import json
import os
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

BIN = Path(__file__).resolve().parent / "bin"


class Scripts(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="herdr-test."))
        self.addCleanup(shutil.rmtree, self.dir)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        self.env = {"HOME": str(self.dir), "TMPDIR": str(self.dir), "PATH": str(self.bin), "LC_ALL": "C.UTF-8",
                    "PYTHONDONTWRITEBYTECODE": "1"}

    def tools(self, *names):
        for name in names:
            (self.bin / name).symlink_to(shutil.which(name))

    def fake(self, name, body):
        path = self.bin / name
        path.write_text(f"#!{shutil.which('bash')}\n{body}\n")
        path.chmod(0o755)


class Sync(Scripts):
    def stopped(self, focused):
        """What herdr-claude-sync stops in 3 seconds when the pane focused has the focus: tab t1
        shows session aaaa1111 in p1 and the diff viewer in p2, tab t2 a shell in p3"""
        self.tools("bash", "cat", "date", "dirname", "env", "grep", "jq", "mkdir", "timeout")
        panes = [("p1", "t1", {"session": "aaaa1111"}), ("p2", "t1", {}), ("p3", "t2", {})]
        (self.dir / "panes").write_text(json.dumps({"result": {"panes": [
            {"pane_id": p, "tab_id": t, "focused": p == focused, "tokens": tokens} for p, t, tokens in panes]}}))
        session = {"id": "aaaa1111", "pid": os.getpid(), "kind": "background", "state": "done", "name": "work"}
        (self.dir / "sessions").write_text(json.dumps([session]))
        self.fake("herdr", f"""case "$1 $2" in
"pane list") cat {self.dir}/panes ;;
"tab list") echo '{{"result": {{"tabs": [{{"tab_id": "t1", "label": "work"}}]}}}}' ;;
esac""")
        self.fake("claude", f"""case $1 in
agents) cat {self.dir}/sessions ;;
stop) echo "$2" >>{self.dir}/stopped ;;
esac""")
        # The loop's sleep: three passes a second apart, then the end.
        self.fake("sleep", f"""echo >>{self.dir}/passes
[[ $(grep -c '' {self.dir}/passes) -le 3 ]] && exec {shutil.which("sleep")} 1""")
        subprocess.run([str(BIN / "herdr-claude-sync")], env=self.env | {"HERDR_CLAUDE_SLEEP_AFTER": "1"}, check=True,
                       stdout=subprocess.DEVNULL)
        stopped = self.dir / "stopped"
        return set(stopped.read_text().split()) if stopped.exists() else set()

    def test_keeps_a_finished_session_whose_tab_is_in_view(self):
        self.assertEqual(self.stopped(focused="p1"), set())

    def test_keeps_it_with_the_focus_in_the_pane_beside_it(self):
        self.assertEqual(self.stopped(focused="p2"), set())

    def test_stops_it_once_another_tab_is_in_view(self):
        self.assertEqual(self.stopped(focused="p3"), {"aaaa1111"})


class SessionList(Scripts):
    def test_reads_transcripts_from_claudes_config_directory(self):
        self.env["CLAUDE_CONFIG_DIR"] = str(self.dir / "config")
        project = self.dir / "config/projects/-w-app"
        project.mkdir(parents=True)
        reply = {"type": "assistant", "message": {"content": [{"type": "text", "text": "All done."}]}}
        (project / "s1.jsonl").write_text(json.dumps(reply, separators=(",", ":")) + "\n")
        session = {"id": "aaaa1111", "sessionId": "s1", "pid": os.getpid(), "state": "done", "name": "work",
                   "cwd": "/w/app", "startedAt": time.time() * 1000}
        self.fake("claude", f"printf '%s' '{json.dumps([session])}'")
        shown = subprocess.run([sys.executable, str(BIN / "herdr-claude-list")], env=self.env, check=True,
                               stdout=subprocess.PIPE, text=True).stdout
        self.assertIn("All done.", shown)


class DiffView(Scripts):
    def test_shows_a_file_that_is_not_utf8(self):
        self.tools("git")
        repo, dump = self.dir / "repo", self.dir / "screen"
        git = ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@example.com"]
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        subprocess.run([*git, "commit", "-q", "--allow-empty", "-m", "base"], check=True)
        subprocess.run([*git, "switch", "-qc", "topic"], check=True)
        (repo / "sjis.txt").write_bytes("price=100 日本語\n".encode("shift_jis"))
        subprocess.run([*git, "add", "."], check=True)
        subprocess.run([*git, "commit", "-q", "-m", "sjis"], check=True)

        env = self.env | {"HERDR_DIFF_VIEW_DUMP": str(dump), "TERM": "xterm-256color", "LINES": "24", "COLUMNS": "100"}
        pid, tty = pty.fork()
        if not pid:
            os.execve(sys.executable, [sys.executable, str(BIN / "herdr-diff-view"), "--cwd", str(repo),
                                       "--base", "main", "--compare", "topic"], env)
        printed, end = b"", time.monotonic() + 10
        while not dump.exists() and time.monotonic() < end:
            if select.select([tty], [], [], 0.1)[0]:
                try:
                    printed += os.read(tty, 65536)
                except OSError:  # Linux: the viewer has ended.
                    break
        if dump.exists():
            time.sleep(0.2)
            os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
        os.close(tty)
        self.assertTrue(dump.exists(), printed.decode(errors="replace")[-300:])
        self.assertRegex(dump.read_text(), "price=100 .*\ufffd")


if __name__ == "__main__":
    unittest.main()
