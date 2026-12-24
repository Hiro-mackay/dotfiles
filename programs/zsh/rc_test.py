"""Behavior of the functions and aliases in programs/zsh/rc.d, with fake commands where the
real ones would reach out or change the machine. Needs python3, zsh, jq, fzf, git and
lsof; changes nothing outside a temporary directory.

  python3 programs/zsh/rc_test.py
"""

import fcntl
import json
import os
import pty
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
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


class Repositories(Shell):
    def setUp(self):
        super().setUp()
        self.root = self.dir / "my src"
        self.fake("ghq", f"""case $1 in
root) echo '{self.root}' ;;
list) echo github.com/me/app ;;
esac""")

    def test_g_previews_the_log(self):
        self.tools("fzf", "git")
        app = self.root / "github.com/me/app"
        git = ["git", "-C", str(app), "-c", "user.name=t", "-c", "user.email=t@example.com"]
        subprocess.run(["git", "init", "-q", str(app)], check=True)
        subprocess.run([*git, "commit", "-q", "--allow-empty", "-m", "MARKER"], check=True)
        self.env["SHELL"] = shutil.which("sh")
        pid, tty = pty.fork()
        if not pid:
            os.execve(self.bin / "zsh", ["zsh", "-fc", f"source {RC}/aliases.zsh; g"], self.env)
        fcntl.ioctl(tty, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 120, 0, 0))
        screen, end = b"", time.monotonic() + 5
        while b"MARKER" not in screen and time.monotonic() < end:
            if select.select([tty], [], [], 0.1)[0]:
                screen += os.read(tty, 65536)
        os.write(tty, b"\x1b")
        os.waitpid(pid, 0)
        os.close(tty)
        self.assertIn(b"MARKER", screen)

    def test_vsync_finds_the_vault_under_ghqs_root(self):
        self.fake("python3", 'echo "$1"')
        shown = self.zsh("aliases", "setopt aliases; eval vsync").stdout
        self.assertEqual(shown, f"{self.root}/github.com/Hiro-mackay/vault/.claude/scripts/sync.py\n")


class Killport(Shell):
    def child(self, code, *args):
        """A Python process running code, once it has printed a line, which is returned too"""
        process = subprocess.Popen([sys.executable, "-c", code, *args], stdout=subprocess.PIPE, text=True)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process, process.stdout.readline().strip()

    def test_kills_every_listener_but_no_client(self):
        self.tools("lsof")
        listen = """import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(); print(s.getsockname()[1], flush=True); time.sleep(60)"""
        connect = """import socket, sys, time
s = socket.create_connection(("127.0.0.1", int(sys.argv[1]))); print(flush=True); time.sleep(60)"""
        first, port = self.child(listen, "0")
        client, _ = self.child(connect, port)
        second, _ = self.child(listen, port)
        result = self.zsh("functions", f"killport {port}")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual([first.wait(5), second.wait(5)], [-signal.SIGTERM] * 2)
        time.sleep(0.2)
        self.assertIsNone(client.poll())


class Ccgo(Shell):
    AWAKE = ["-a disablesleep 1", "-b powernap 0"]
    RESTORED = ["-a disablesleep 0", "-b powernap 1"]

    def setUp(self):
        super().setUp()
        self.tools("cat", "sleep")
        # Nobody types a password once claude runs, and by its end sudo asks for it again.
        self.fake("sudo", f'[ ! -e {self.dir}/started ] && exec "$@"')
        self.fake("pmset", f'echo "$*" >>{self.dir}/pmset')

    def settings(self, count):
        """What pmset was told, once it is count lines or 10 seconds are over"""
        log, end = self.dir / "pmset", time.monotonic() + 10
        while time.monotonic() < end:
            lines = log.read_text().splitlines() if log.exists() else []
            if len(lines) >= count:
                break
            time.sleep(0.1)
        return lines

    def test_restores_when_claude_ends(self):
        self.fake("claude", f": >{self.dir}/started\ncat {self.dir}/pmset >{self.dir}/during")
        self.zsh("darwin", "ccgo")
        self.assertEqual((self.dir / "during").read_text().splitlines(), self.AWAKE)
        self.assertEqual(self.settings(4), self.AWAKE + self.RESTORED)

    def test_restores_when_the_terminal_closes(self):
        self.fake("claude", f": >{self.dir}/started\nexec sleep 60")
        pid, tty = pty.fork()
        if not pid:
            os.execve(self.bin / "zsh", ["zsh", "-fi"], self.env)
        os.write(tty, f"source {RC}/darwin.zsh; ccgo\n".encode())
        end = time.monotonic() + 10
        while not (self.dir / "started").exists() and time.monotonic() < end:
            if select.select([tty], [], [], 0.1)[0]:
                os.read(tty, 65536)
        self.assertEqual(self.settings(2), self.AWAKE)
        os.close(tty)
        os.waitpid(pid, 0)
        self.assertEqual(self.settings(4), self.AWAKE + self.RESTORED)

    def test_does_not_start_without_the_password(self):
        self.fake("sudo", "exit 1")
        self.fake("claude", f": >{self.dir}/started")
        self.assertNotEqual(self.zsh("darwin", "ccgo").returncode, 0)
        self.assertFalse((self.dir / "started").exists())


if __name__ == "__main__":
    unittest.main()
