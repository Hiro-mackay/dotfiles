"""dotup: pull, build, activate and upgrade, with every phase and sub-phase timed.

Run through `nix run .#switch` (nix/switch.nix). By default it only builds and activates
the configuration (install.sh); --full adds pull, brew and mise (the `dotup` function).
"""

import codecs
import json
import os
import queue
import re
import shutil
import subprocess
import sys
import threading
import time
from collections import deque
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Callable

IS_DARWIN = os.uname().sysname == "Darwin"
CURRENT_SYSTEM = "/run/current-system"
LOG_KEEP = 20
WINDOW_ROWS = 4
TAIL_ROWS = 30
FRAMES = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
GREEN, RED, DIM, RESET = "\x1b[32m", "\x1b[31m", "\x1b[2m", "\x1b[0m"
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
STORE = re.compile(r"/nix/store/[0-9a-z]{32}-")
HASH = re.compile(r"\b([0-9a-z]{6})[0-9a-z]{20,}\b")
ATTENTION = re.compile(r"(warning|error):", re.I)


class Fail(Exception):
    pass


def fmt(seconds):
    s = int(seconds + 0.5)
    h, rest = divmod(s, 3600)
    m, s = divmod(rest, 60)
    if h:
        return f"{h}h{m:02d}m{s:02d}s"
    return f"{m}m{s:02d}s" if m else f"{s}s"


def tilde(path):
    home = str(Path.home())
    return "~" + str(path)[len(home):] if str(path).startswith(home) else str(path)


def clip(text, width):
    return text if len(text) <= width else text[: max(width - 1, 0)] + "…"


def row(symbol, name, duration, detail, cols=None, color=None):
    """One result or running line. color None: plain text; "": styled, symbol uncolored."""
    if cols:
        detail = clip(detail, cols - 1 - 2 - 11 - 8)
    if color is None:
        return f"{symbol} {name:<11}{duration:<8}{detail}".rstrip()
    shown = f"{color}{symbol}{RESET}" if color else symbol
    return f"{shown} {name:<11}{DIM}{duration:<8}{RESET}{detail}".rstrip()


class Entry:
    def __init__(self, text, live=False):
        self.text, self.live = text, live


class Run:
    """The phase being executed: its sub-phase clock, output window and tail."""

    def __init__(self, name, ui):
        self.name, self.ui = name, ui
        self.start = self.mark = time.monotonic()
        self.sub = {}
        self.cur = None
        self.window = deque(maxlen=WINDOW_ROWS)
        self.tail = deque(maxlen=TAIL_ROWS)
        self.watch = None

    def elapsed(self):
        return time.monotonic() - self.start

    def enter(self, sub):
        if sub == self.cur:
            return
        now = time.monotonic()
        if self.cur:
            self.sub[self.cur] += now - self.mark
        self.mark, self.cur = now, sub
        if sub:
            self.sub.setdefault(sub, 0.0)
            self.ui.log(self.name, f"sub-phase {sub}")

    def seconds(self, sub):
        extra = time.monotonic() - self.mark if sub == self.cur else 0.0
        return self.sub.get(sub, 0.0) + extra

    def parts(self, order=()):
        keys = [k for k in order if k in self.sub] + [k for k in self.sub if k not in order]
        return [f"{k} {fmt(self.sub[k])}" for k in keys if self.sub[k] >= 0.5]

    def detail(self):
        return f"{self.cur} {fmt(self.seconds(self.cur))}" if self.cur else ""

    def line(self, text, replace=False):
        """A finished output line: logged, watched, and shown in the window."""
        text = text.rstrip()
        self.ui.log(self.name, text)
        self.tail.append(text)
        if self.watch:
            self.watch(text)
        last = self.window[-1] if self.window else None
        if ATTENTION.search(text):
            if replace and last and last.live:
                self.window.pop()
            self.ui.keep(text)
            return None
        if replace and last and last.live:
            last.text, last.live = text, False
            return last
        entry = Entry(text)
        self.window.append(entry)
        return entry

    def live(self, text, replace=False):
        """A progress line that a later \\r overwrites; only the window shows it."""
        last = self.window[-1] if self.window else None
        if replace and last and last.live:
            last.text = text.rstrip()
        else:
            self.window.append(Entry(text.rstrip(), live=True))


class Lines:
    """Collects the finished lines of a stream, e.g. the store paths nix prints."""

    def __init__(self):
        self.lines = []

    def line(self, text, replace=False):
        if text.strip():
            self.lines.append(text.strip())

    def live(self, text, replace=False):
        pass


class Stream:
    """Splits output on \\n and \\r. A \\r-terminated segment is a progress update that
    the next segment replaces, so a curl progress bar shows its last state."""

    def __init__(self, handler):
        self.handler, self.buf, self.chain, self.last = handler, "", False, ""

    def feed(self, data):
        parts = re.split(r"(\r\n|\n|\r)", self.buf + data)
        self.buf = parts.pop()
        for text, sep in zip(parts[::2], parts[1::2]):
            self.segment(ANSI.sub("", text), sep != "\r")

    def segment(self, text, final):
        if not final:
            if text.strip():
                self.handler.live(text, self.chain)
                self.chain, self.last = True, text
        elif text.strip():
            self.handler.line(text, self.chain)
            self.chain = False
        elif self.chain:
            self.handler.line(self.last, True)
            self.chain = False

    def close(self):
        if self.buf:
            self.segment(ANSI.sub("", self.buf), True)
            self.buf = ""
        elif self.chain:
            self.segment("", True)


class Ui:
    """Terminal output and the log file. Off a terminal it prints the log lines."""

    def __init__(self, log_dir, t0, path=None):
        self.tty = sys.stdout.isatty()
        self.t0 = t0
        self.run = None
        self.region = 0
        self.last_draw = 0.0
        self.frame = 0
        log_dir.mkdir(parents=True, exist_ok=True)
        self.path = Path(path) if path else log_dir / f"{datetime.now():%Y%m%d-%H%M%S}.log"
        self.file = open(self.path, "a", encoding="utf-8")
        for old in sorted(log_dir.glob("*.log"))[:-LOG_KEEP]:
            old.unlink(missing_ok=True)
        if self.tty:
            self.write("\x1b[?25l")

    def write(self, text):
        sys.stdout.write(text)
        sys.stdout.flush()

    def close(self):
        if self.tty:
            self.write("\x1b[?25h")

    def cols(self):
        return max(shutil.get_terminal_size().columns, 30)

    def log(self, phase, text):
        spent = int(time.monotonic() - self.t0)
        line = f"{datetime.now():%H:%M:%S} +{spent // 60:02d}:{spent % 60:02d} {phase} {text}"
        self.file.write(line + "\n")
        self.file.flush()
        if not self.tty:
            self.write(line + "\n")

    def erase(self):
        if self.region:
            self.write(f"\x1b[{self.region}A\x1b[J")
            self.region = 0

    def keep(self, text):
        """A warning or error: printed above the window and left on screen."""
        if self.tty:
            self.erase()
            self.write(text + "\n")
            self.draw(force=True)

    def draw(self, force=False):
        run = self.run
        if not self.tty or run is None:
            return
        now = time.monotonic()
        if not force and now - self.last_draw < 0.15:
            return
        self.last_draw = now
        cols = self.cols()
        self.frame += 1
        lines = [row(FRAMES[self.frame % len(FRAMES)], run.name, fmt(run.elapsed()), run.detail(), cols, "")]
        for entry in run.window:
            text = HASH.sub(r"\1…", STORE.sub("…-", entry.text)).expandtabs(4)
            lines.append(f"    {DIM}{clip(text, cols - 5)}{RESET}")
        up = f"\x1b[{self.region}A" if self.region else ""
        self.write(up + "".join(f"\x1b[2K{line}\n" for line in lines) + "\x1b[J")
        self.region = len(lines)

    def begin(self, name):
        self.run = Run(name, self)
        self.log(name, "start")
        self.draw(force=True)
        return self.run

    def pause(self):
        """Hand the terminal to a child that prompts."""
        self.erase()
        run, self.run = self.run, None
        return run

    def resume(self, run):
        self.run = run
        self.draw(force=True)

    def finish(self, run, summary, ok=True, why=""):
        self.run = None
        dur = fmt(run.elapsed())
        verb = "done" if ok else "failed"
        self.log(run.name, f"{verb} in {dur}" + (f": {summary or why}" if summary or why else ""))
        self.erase()
        if ok:
            self.write(row("✓", run.name, dur, summary, self.cols() if self.tty else None, GREEN if self.tty else None) + "\n")
            return
        self.write(row("✗", run.name, dur, "failed", None, RED if self.tty else None) + "\n")
        if why:
            self.write(f"    {why}\n")
        if self.tty:
            self.write("".join(f"    {line}\n" for line in run.tail))
        self.write(f"\nlog {tilde(self.path)}\n")


def spawn(run, argv, *, env=None, cwd=None, out=None, err=None):
    """Runs argv and returns its exit code, feeding the output through run. With err,
    stderr is a separate stream for that handler and stdout goes to out."""
    run.ui.log(run.name, "$ " + " ".join(argv))
    out = out or run
    try:
        proc = subprocess.Popen(
            argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE if err else subprocess.STDOUT, env=env, cwd=cwd,
        )
    except OSError as e:
        raise Fail(f"{argv[0]}: {e.strerror}") from e
    q = queue.Queue()
    streams = {"out": Stream(out)}
    pipes = [("out", proc.stdout)]
    if err:
        streams["err"] = Stream(err)
        pipes.append(("err", proc.stderr))

    def pump(name, pipe):
        decoder = codecs.getincrementaldecoder("utf-8")("replace")
        while chunk := os.read(pipe.fileno(), 65536):
            q.put((name, decoder.decode(chunk)))
        q.put((name, None))

    for name, pipe in pipes:
        threading.Thread(target=pump, args=(name, pipe), daemon=True).start()
    try:
        open_streams = len(pipes)
        while open_streams:
            try:
                name, data = q.get(timeout=0.2)
            except queue.Empty:
                pass
            else:
                if data is None:
                    open_streams -= 1
                else:
                    streams[name].feed(data)
            run.ui.draw()
        for stream in streams.values():
            stream.close()
        return proc.wait()
    finally:
        # Ctrl-C reached the child too. Let it clean up first: brew puts the previous keg
        # back and links it again when interrupted mid-upgrade.
        if proc.poll() is None:
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()


def require(run, argv, **kw):
    rc = spawn(run, argv, **kw)
    if rc:
        raise Fail(f"{argv[0]} exited with status {rc}")


def capture(argv):
    try:
        return subprocess.run(argv, check=True, capture_output=True, text=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError) as e:
        raise Fail(f"{' '.join(argv)}: {e}") from e


@dataclass
class Ctx:
    dir: str
    source: str
    full: bool
    force: bool
    upgrade: bool
    darwin: bool
    built: str = ""
    # Set by pull when it brought a new dotup: main restarts on the new version.
    restart: bool = False
    unchanged: bool = False
    sudo_stop: threading.Event | None = None

    @property
    def flake(self):
        # dotup pulls first, so it builds the working tree it pulled into. A plain switch
        # builds the flake it was started from (a worktree, a clone, or GitHub), so the
        # edits applied are the ones the user is looking at.
        return os.path.realpath(self.dir) if self.full else f"path:{self.source}"


def pull(ctx, run):
    git = ["git", "-C", ctx.dir]
    before = capture(git + ["rev-parse", "HEAD"])
    # On the terminal, not through spawn: a passphrase or credential prompt would be
    # erased by the redraw.
    # --quiet: a prompt still shows, "Already up to date." does not.
    argv = git + ["pull", "--ff-only", "--quiet"]
    run.ui.log(run.name, "$ " + " ".join(argv))
    paused = run.ui.pause()
    rc = subprocess.run(argv).returncode
    run.ui.resume(paused)
    if rc:
        raise Fail(f"git pull exited with status {rc}")
    after = capture(git + ["rev-parse", "HEAD"])
    if before == after:
        return "up to date"
    # This process runs the dotup built before the pull; a new one would only take effect
    # on the next run.
    ctx.restart = bool(subprocess.run(
        git + ["diff", "--quiet", before, after, "--", "nix/dotup.py", "nix/switch.nix"]).returncode)
    count = capture(git + ["rev-list", "--count", f"{before}..{after}"])
    subject = capture(git + ["log", "-1", "--format=%s", after])
    return f"{count} commit{'' if count == '1' else 's'}  {subject}"


def sudo(ctx, run):
    if subprocess.run(["sudo", "-n", "true"], capture_output=True).returncode:
        paused = run.ui.pause()
        rc = subprocess.run(["sudo", "-v"]).returncode
        run.ui.resume(paused)
        if rc:
            raise Fail("sudo: authentication failed")
    stop = threading.Event()
    ctx.sudo_stop = stop

    def keepalive():
        while not stop.wait(60):
            subprocess.run(["sudo", "-n", "-v"], capture_output=True)

    threading.Thread(target=keepalive, daemon=True).start()
    return ""


def category(kind, fields, text):
    """The nix activity kinds that the nix phase times as query, download or build."""
    if kind == 109:
        return "query"
    if kind == 101:
        url = fields[0] if fields and isinstance(fields[0], str) else text
        if re.search(r"\.narinfo\b", url):
            return "query"
        if re.search(r"/nar/|\.nar(\.\w+)?\b", url):
            return "download"
        return None
    if kind in (100, 108):
        return "download"
    return "build" if kind == 105 else None


class NixLog:
    """Reads nix's --log-format internal-json from stderr. The time between two events
    belongs to the most recently started activity that is still running; with none
    running (evaluating, or before the first activity) it is eval."""

    def __init__(self, run):
        self.run, self.active, self.entries, self.paths = run, {}, {}, 0

    def live(self, text, replace=False):
        pass

    def line(self, text, replace=False):
        if not text.startswith("@nix "):
            self.run.line(text)
            return
        try:
            ev = json.loads(text[5:])
        except ValueError:
            self.run.line(text)
            return
        action, ident = ev.get("action"), ev.get("id")
        fields = ev.get("fields") or []
        if action == "start":
            kind, body = ev.get("type", 0), ev.get("text") or ""
            cat = category(kind, fields, body)
            self.active[ident] = (cat, kind)
            if kind in (105, 108):
                self.paths += 1
            if body:
                self.entries[ident] = (self.run.line(body), body, cat)
        elif action == "stop":
            self.active.pop(ident, None)
            self.entries.pop(ident, None)
        elif action == "result":
            kind = ev.get("type")
            if kind in (101, 107) and fields:
                self.run.line(str(fields[0]))
            elif kind == 104 and fields:
                self.run.ui.log(self.run.name, f"phase {fields[0]}")
            elif kind == 105 and ident in self.entries and len(fields) > 1:
                entry, body, cat = self.entries[ident]
                if entry and cat == "download" and fields[1]:
                    entry.text = f"{body} {fields[0] / 2**20:.1f}/{fields[1] / 2**20:.1f} MiB"
        elif action == "msg" and ev.get("msg") and not ev["msg"].startswith("evaluating file "):
            # -v is for the activity events; its one line per evaluated file is noise.
            for part in ev["msg"].splitlines():
                if part.strip():
                    self.run.line(part)
        self.run.enter(next((c for c, _ in reversed(list(self.active.values())) if c), "eval"))


def check_gitconfig(run):
    # ~/.gitconfig is read after the dotfiles' git settings and overrides them, accounts
    # included. Without it, `git config --global` fails on the read-only settings instead
    # of quietly writing there (e.g. an onboarding guide setting another email for every
    # repository). Checked on every run, activation or not: an empty one goes, one with
    # content is reported and left alone.
    path = Path.home() / ".gitconfig"
    if path.is_file() and not path.is_symlink():
        if path.stat().st_size:
            run.line(
                "warning: ~/.gitconfig overrides the git settings from the dotfiles, accounts "
                "included; move what it needs to ~/.gitconfig.accounts, then remove it"
            )
        else:
            path.unlink()


def nix(ctx, run):
    check_gitconfig(run)
    attr = (
        "darwinConfigurations.default.system"
        if ctx.darwin
        else f"homeConfigurations.{os.uname().machine}-linux.activationPackage"
    )
    argv = [
        "nix", "build", "--impure", "--no-link", "--print-out-paths",
        "--log-format", "internal-json", "-v", f"{ctx.flake}#{attr}",
    ]
    log, paths = NixLog(run), Lines()
    run.enter("eval")
    rc = spawn(run, argv, out=paths, err=log)
    run.enter(None)
    if rc or not paths.lines:
        raise Fail(f"nix build exited with status {rc}")
    ctx.built = paths.lines[0]
    if ctx.darwin and not ctx.force and not changed(ctx, run):
        ctx.unchanged = True
        return "unchanged"
    return " · ".join(run.parts(("eval", "query", "download", "build")) + ([f"{log.paths} paths"] if log.paths else []))


def changed(ctx, run):
    """The system built from this flake is the running one and every declared cask is
    installed (one that failed before still gets retried)."""
    try:
        if os.readlink(CURRENT_SYSTEM) != ctx.built:
            return True
    except OSError:
        return True
    try:
        found = re.search(r"/nix/store/[a-z0-9]{32}-Brewfile", (Path(ctx.built) / "activate").read_text())
    except OSError:
        found = None
    if not found:
        return False
    if not shutil.which("brew"):
        return True
    env = dict(os.environ, HOMEBREW_NO_AUTO_UPDATE="1")
    return bool(spawn(run, ["brew", "bundle", "check", "--no-upgrade", f"--file={found.group(0)}"], env=env))


def activate(ctx, run):
    # nh builds as the invoking user and elevates only the activation step, so this works
    # before darwin-rebuild exists. --no-rom: no live build monitor, this window shows the
    # output (its old name --no-nom goes in nh 5.0). nh prints activation (Homebrew,
    # defaults, home-manager) as it goes, which is where the sub-phases are told apart.
    # nh darwin rejects a store path ("Nix doesn't support nix store installables", nh
    # 4.5.2), so on macOS nh evaluates the flake again; nh home takes the built path.
    if ctx.darwin:
        argv = ["nh", "darwin", "switch", "--no-rom", ctx.flake, "-H", "default", "--", "--impure"]
        marks = (("homebrew bundle", "brew bundle"), ("activating home-manager", "home-manager"))
        run.enter("system")

        def watch(text):
            for needle, sub in marks:
                if needle in text.lower():
                    run.enter(sub)

        run.watch = watch
    else:
        argv = ["nh", "home", "switch", "--no-rom", ctx.built, "-b", "backup", "--", "--impure"]
        run.enter("home-manager")
    require(run, argv)
    run.enter(None)
    return " · ".join(run.parts())


def brew(ctx, run):
    run.enter("update")
    require(run, ["brew", "update"])
    upgrading = re.compile(r"^==> Upgrading (\S+)$")

    def watch(text):
        found = upgrading.match(text)
        if found:
            run.enter(found.group(1))

    run.watch = watch
    run.enter(None)
    require(run, ["brew", "upgrade"], env=dict(os.environ, HOMEBREW_NO_AUTO_UPDATE="1"))
    run.enter(None)
    if all(k == "update" for k in run.sub):
        return "up to date"
    return " · ".join(run.parts(("update",)))


def installed_tools(home):
    """Tool -> installed versions, from mise itself rather than its progress output, which
    marks every tool it checks with the same ✓ as one it installed."""
    try:
        out = subprocess.run(["mise", "ls", "--installed", "--json"], cwd=home, capture_output=True, text=True).stdout
        tools = json.loads(out or "{}")
    except (OSError, ValueError):
        return {}
    return {
        tool: {v["version"] for v in versions if isinstance(v, dict) and "version" in v}
        for tool, versions in tools.items()
        if isinstance(versions, list)
    }


def mise(ctx, run):
    # From $HOME, so only the global tools are handled, not those of the project dotup was
    # run from.
    home = str(Path.home())
    before = installed_tools(home)
    require(run, ["mise", "install", "--yes"], cwd=home)
    if ctx.upgrade:
        require(run, ["mise", "upgrade", "--yes"], cwd=home)
    after = installed_tools(home)
    new = [
        f"{re.split(r'[:/]', tool)[-1]} {v}"
        for tool, versions in after.items()
        for v in sorted(versions - before.get(tool, set()))
    ]
    return " · ".join(new) or "up to date"


@dataclass(frozen=True)
class Phase:
    name: str
    applies: Callable[[Ctx], bool]
    run: Callable[[Ctx, Run], str]


PHASES = (
    Phase("pull", lambda c: c.full and RESUME not in os.environ, pull),
    Phase("sudo", lambda c: c.darwin, sudo),
    Phase("nix", lambda c: True, nix),
    Phase("activate", lambda c: not c.unchanged, activate),
    Phase("brew", lambda c: c.full and c.upgrade and c.darwin and bool(shutil.which("brew")), brew),
    Phase("mise", lambda c: c.full, mise),
)

USAGE = """usage: dotup [--full] [--force] [--no-upgrade | -nu]

  --full           also pull the repository, upgrade Homebrew apps, install and upgrade mise tools
  --force          activate even when the macOS configuration is unchanged
  --no-upgrade/-nu with --full: upgrade nothing (missing mise tools are still installed)
"""


# Set when dotup restarts itself after pulling a new version of itself: {"log", "started"}.
RESUME = "DOTUP_RESUME"


def restart(ctx, ui, argv):
    """Runs the pulled dotup for the remaining phases, in this terminal and log."""
    ui.log("pull", "dotup itself changed; continuing on the new version")
    ui.close()
    ui.file.close()
    resume = json.dumps({"log": str(ui.path), "started": time.time() - (time.monotonic() - ui.t0)})
    argv = ["nix", "run", f"{os.path.realpath(ctx.dir)}#switch", "--", *argv]
    os.execvpe("nix", argv, dict(os.environ, **{RESUME: resume}))


def main(argv, darwin=IS_DARWIN):
    if {"-h", "--help"} & set(argv):
        print(USAGE, end="")
        return 0
    unknown = set(argv) - {"--full", "--force", "--no-upgrade", "-nu"}
    if unknown:
        print(f"dotup: unknown option {sorted(unknown)[0]}\n{USAGE}", end="", file=sys.stderr)
        return 2
    resume = json.loads(os.environ.get(RESUME) or "{}")
    t0 = time.monotonic() - (time.time() - resume["started"] if resume else 0)
    ctx = Ctx(
        dir=os.environ.get("DOTFILES_DIR") or os.getcwd(),
        source=os.environ["DOTFILES_SOURCE"],
        full="--full" in argv,
        force="--force" in argv,
        upgrade=not {"--no-upgrade", "-nu"} & set(argv),
        darwin=darwin,
    )
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    ui = Ui(state / "dotup", t0, resume.get("log"))
    if not resume:
        ui.write(f"{'dotup' if ctx.full else 'switch'}  {tilde(ctx.dir) if ctx.full else ctx.source}\n\n")
    run = None
    try:
        for phase in PHASES:
            if not phase.applies(ctx):
                continue
            run = ui.begin(phase.name)
            try:
                summary = phase.run(ctx, run)
            except Fail as e:
                ui.finish(run, "", ok=False, why=str(e))
                return 1
            ui.finish(run, summary)
            run = None
            if ctx.restart:
                restart(ctx, ui, argv)
        total = fmt(time.monotonic() - t0)
        ui.log("total", f"done in {total}")
        ui.write(f"\ndone in {total}   log {tilde(ui.path)}\n")
        return 0
    except KeyboardInterrupt:
        if run:
            ui.finish(run, "", ok=False, why="interrupted")
        return 130
    finally:
        if ctx.sudo_stop:
            ctx.sudo_stop.set()
        ui.close()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
