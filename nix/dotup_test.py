"""Terminal behavior of nix/dotup.py, run on a pseudo-terminal with fake nix, nh, git,
sudo and mise. Needs python3 and git; changes nothing outside a temporary directory.

  python3 nix/dotup_test.py
"""

import json
import os
import pty
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

DOTUP_DIR = Path(__file__).resolve().parent
SOURCE = "/nix/store/" + "b" * 32 + "-source"
BUILT = "/nix/store/" + "a" * 32 + "-built"
PROMPT = "Enter passphrase for key '/home/u/.ssh/id_ed25519': "
REAL_GIT = shutil.which("git")


class Screen:
    """Enough of a VT100 for what dotup and a prompt write."""

    def __init__(self, rows=24):
        self.rows = rows
        self.lines = [""] * rows
        self.y = self.x = 0

    def feed(self, data):
        i = 0
        while i < len(data):
            m = re.match(r"\x1b\[(\??)([0-9;]*)([A-Za-z])", data[i:])
            if m:
                private, arg, cmd = m.groups()
                if not private and cmd == "A":
                    self.y = max(self.y - int(arg or 1), 0)
                elif not private and cmd == "K" and arg == "2":
                    self.lines[self.y] = ""
                elif not private and cmd == "J":
                    self.lines[self.y] = self.lines[self.y][: self.x]
                    self.lines[self.y + 1:] = [""] * (self.rows - self.y - 1)
                i += m.end()
                continue
            ch = data[i]
            if ch == "\n":
                if self.y == self.rows - 1:
                    self.lines = self.lines[1:] + [""]
                else:
                    self.y += 1
            elif ch == "\r":
                self.x = 0
            else:
                line = self.lines[self.y].ljust(self.x)
                self.lines[self.y] = line[: self.x] + ch + line[self.x + 1:]
                self.x += 1
            i += 1

    def text(self):
        return "\n".join(line.rstrip() for line in self.lines).rstrip()


class Sandbox:
    def __init__(self):
        self.dir = Path(tempfile.mkdtemp(prefix="dotup-test."))
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        self.repo = self.dir / "repo"
        subprocess.run([REAL_GIT, "init", "-q", str(self.repo)], check=True)
        subprocess.run(
            [REAL_GIT, "-C", str(self.repo), "-c", "user.email=t@t", "-c", "user.name=t",
             "commit", "-q", "--allow-empty", "-m", "init"],
            check=True,
        )
        self.fake("nix", f"echo {BUILT}")
        self.fake("nh", f'printf "%s\\n" "$*" >>"{self.dir}/nh-argv"')
        self.fake("sudo", "exit 0")
        self.fake("mise", "exit 0")
        self.fake("git", f'case "$*" in *"pull --ff-only"*) exit 0 ;; esac\nexec {REAL_GIT} "$@"')

    def fake(self, name, body):
        path = self.bin / name
        path.write_text(f"#!/bin/bash\n{body}\n")
        path.chmod(0o755)

    def read(self, name):
        path = self.dir / name
        return path.read_text() if path.exists() else ""

    def run(self, argv, darwin=False, ready=None, keys=None, settle=0.6, timeout=15):
        """Runs dotup.main(argv) on a pty. Once ready(raw output) holds, waits settle
        seconds (several redraws), keeps the screen, then types keys."""
        env = dict(
            os.environ,
            PATH=f"{self.bin}:{os.environ['PATH']}",
            HOME=str(self.dir),
            XDG_STATE_HOME=str(self.dir / "state"),
            DOTFILES_DIR=str(self.repo),
            DOTFILES_SOURCE=SOURCE,
            PYTHONDONTWRITEBYTECODE="1",
            COLUMNS="100",
            LINES="24",
        )
        code = (f"import sys; sys.path.insert(0, {str(DOTUP_DIR)!r}); import dotup; "
                f"sys.exit(dotup.main({argv!r}, darwin={darwin!r}))")
        pid, fd = pty.fork()
        if pid == 0:
            os.execve(sys.executable, [sys.executable, "-c", code], env)
        screen, raw, shown, ready_at = Screen(), "", None, None
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if select.select([fd], [], [], 0.05)[0]:
                try:
                    chunk = os.read(fd, 65536).decode("utf-8", "replace")
                except OSError:
                    break
                if not chunk:
                    break
                raw += chunk
                screen.feed(chunk)
            if ready and ready_at is None and ready(raw):
                ready_at = time.monotonic()
            if ready_at is not None and shown is None and time.monotonic() - ready_at >= settle:
                shown = screen.text()
                if keys:
                    os.write(fd, keys)
        else:
            os.kill(pid, 9)
        _, status = os.waitpid(pid, 0)
        os.close(fd)
        return os.waitstatus_to_exitcode(status), shown, raw


class DotupTest(unittest.TestCase):
    def setUp(self):
        self.box = Sandbox()
        self.addCleanup(shutil.rmtree, self.box.dir, True)

    def test_prompt_from_git_pull_stays_on_screen_and_gets_the_answer(self):
        self.box.fake("git", f"""case "$*" in *"pull --ff-only"*)
  printf "%s" "{PROMPT}" >/dev/tty
  IFS= read -r answer </dev/tty
  printf "%s" "$answer" >"{self.box.dir}/answer"
  exit 0 ;;
esac
exec {REAL_GIT} "$@"
""")
        code, shown, _ = self.box.run(["--full", "-nu"], ready=lambda raw: PROMPT in raw, keys=b"secret\n")
        self.assertIn(PROMPT.strip(), shown or "", "the prompt is still on screen after several redraws")
        self.assertEqual(self.box.read("answer"), "secret", "git read the answer typed on the terminal")
        self.assertEqual(code, 0)

    def test_ctrl_c_lets_the_running_child_finish_its_cleanup(self):
        self.box.fake("nh", f"""echo started >"{self.box.dir}/nh-trace"
trap 'sleep 0.3; echo cleaned >>"{self.box.dir}/nh-trace"; exit 130' INT
sleep 30 &
wait""")
        code, _, raw = self.box.run([], ready=lambda raw: "started" in self.box.read("nh-trace"), settle=0.3, keys=b"\x03")
        self.assertEqual(self.box.read("nh-trace").split(), ["started", "cleaned"], "nh finished its INT handler")
        self.assertEqual(code, 130)
        self.assertIn("\x1b[?25h", raw, "the cursor is shown again")

    def test_macos_hands_nh_the_flake_not_the_built_store_path(self):
        code, _, _ = self.box.run(["--force"], darwin=True)
        self.assertEqual(code, 0)
        code, _, _ = self.box.run(["--full", "--force", "-nu"], darwin=True)
        self.assertEqual(code, 0)
        plain, full = self.box.read("nh-argv").splitlines()
        self.assertIn(f"path:{SOURCE} -H default", plain, "a plain switch hands nh the flake it was started from")
        self.assertIn(f"{os.path.realpath(self.box.repo)} -H default", full, "dotup hands nh the pulled working tree")
        self.assertNotIn(BUILT, plain + full, "nh darwin rejects a store path")

    def fake_mise(self, upgraded):
        tools = '"deno": [{"version": "2.9.8"}], "node": [{"version": "24.24.0"}'
        after = tools + (', {"version": "24.25.0"}' if upgraded else "")
        self.box.fake("mise", f"""case "$1" in
  ls) if [ -e "{self.box.dir}/upgraded" ]; then echo '{{{after}]}}'; else echo '{{{tools}]}}'; fi ;;
  upgrade) echo "mise ✓ deno  1ms"; echo "mise ✓ node  1ms"; touch "{self.box.dir}/upgraded" ;;
  *) echo "mise ⇢ deno@latest  0ms · already installed" ;;
esac""")

    def mise_row(self):
        code, _, raw = self.box.run(["--full"])
        self.assertEqual(code, 0)
        return next(line for line in rendered(raw).splitlines() if "✓ mise" in line)

    def test_mise_lists_only_the_versions_it_installed(self):
        self.fake_mise(upgraded=True)
        row = self.mise_row()
        self.assertIn("node 24.25.0", row)
        self.assertNotIn("deno", row, "a tool mise only checked is not listed")

    def test_mise_says_up_to_date_when_nothing_changed(self):
        self.fake_mise(upgraded=False)
        self.assertIn("up to date", self.mise_row())

    def fake_pull(self, path):
        repo = self.box.repo
        self.box.fake("git", f"""case "$*" in *"pull --ff-only"*)
  mkdir -p "{repo}/$(dirname {path})" && echo changed >>"{repo}/{path}"
  {REAL_GIT} -C "{repo}" add -A
  exec {REAL_GIT} -C "{repo}" -c user.email=t@t -c user.name=t commit -q -m "change {path}" ;;
esac
exec {REAL_GIT} "$@"
""")
        self.box.fake("nix", f"""case "$1" in
  run) printf "%s\\n" "$*" >"{self.box.dir}/nix-run"; printf "%s" "$DOTUP_RESUME" >"{self.box.dir}/resume" ;;
  *) echo {BUILT} ;;
esac""")

    def test_a_pulled_dotup_takes_over_the_rest_of_the_run(self):
        self.fake_pull("nix/dotup.py")
        code, _, raw = self.box.run(["--full", "-nu"])
        raw = rendered(raw)
        self.assertEqual(code, 0)
        self.assertIn(f"run {os.path.realpath(self.box.repo)}#switch -- --full -nu", self.box.read("nix-run"))
        resume = json.loads(self.box.read("resume"))
        self.assertTrue(Path(resume["log"]).exists(), "the new dotup writes to the same log")
        self.assertIn("✓ pull", raw)
        self.assertNotIn("✓ mise", raw, "the old dotup stops after pull")

    def test_a_pull_that_leaves_dotup_alone_does_not_restart(self):
        self.fake_pull("README.md")
        code, _, raw = self.box.run(["--full", "-nu"])
        raw = rendered(raw)
        self.assertEqual(code, 0)
        self.assertEqual(self.box.read("nix-run"), "")
        self.assertIn("✓ mise", raw)

    def test_a_resumed_dotup_skips_pull_and_counts_from_the_first_start(self):
        log = self.box.dir / "state" / "dotup" / "first.log"
        log.parent.mkdir(parents=True)
        log.write_text("12:00:00 +00:00 pull up to date\n")
        os.environ["DOTUP_RESUME"] = json.dumps({"log": str(log), "started": time.time() - 65})
        self.addCleanup(os.environ.pop, "DOTUP_RESUME")
        code, _, raw = self.box.run(["--full", "-nu"])
        raw = rendered(raw)
        self.assertEqual(code, 0)
        self.assertNotIn("dotup  ", raw, "no second header")
        self.assertNotIn("✓ pull", raw)
        self.assertRegex(raw, r"done in 1m0[5-9]s")
        self.assertTrue(log.read_text().startswith("12:00:00 +00:00 pull"), "appends to the first log")


def rendered(raw):
    screen = Screen(rows=60)
    screen.feed(raw)
    return screen.text()


if __name__ == "__main__":
    unittest.main()
