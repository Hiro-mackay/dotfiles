"""Behavior of the scripts in programs/herdr/bin, with fake herdr and claude commands. Needs
python3, bash and jq; changes nothing outside a temporary directory.

  python3 programs/herdr/bin_test.py
"""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

BIN = Path(__file__).resolve().parent / "bin"


class Scripts(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="herdr-test."))
        self.addCleanup(shutil.rmtree, self.dir)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        self.env = {"HOME": str(self.dir), "TMPDIR": str(self.dir), "PATH": str(self.bin), "LC_ALL": "C.UTF-8"}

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


if __name__ == "__main__":
    unittest.main()
