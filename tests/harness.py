"""Test helpers: run the hook files' functions and parse OSC 7501 reports."""

import base64
import fcntl
import os
import pty
import re
import shutil
import signal
import struct
import subprocess
import tempfile
import termios
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHELLS = ("zsh", "bash", "fish")
HOOKS = {sh: ROOT / "shell" / f"rex-shell-progress.{sh}" for sh in SHELLS}


def shells():
    """Shells whose hook file exists and whose binary is on PATH."""
    return [sh for sh in SHELLS if HOOKS[sh].exists() and shutil.which(sh)]


def base_env(tmp):
    """A clean environment, built from scratch rather than from os.environ."""
    return {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": str(tmp),
        "TERM": "xterm-256color",
        "LANG": "en_US.UTF-8",
        "REX_BLOCK": "block:test",
    }


def _merge(env, extra):
    for key, value in (extra or {}).items():
        if value is None:
            env.pop(key, None)
        else:
            env[key] = value
    return env


def _encode(text):
    return text.encode("utf-8", "surrogateescape")


def _argv(shell, script):
    exe = shutil.which(shell).encode()  # absolute, so tests may change PATH
    if shell == "zsh":
        return [exe, b"-f", b"-c", script]
    if shell == "bash":
        return [exe, b"--norc", b"--noprofile", b"-c", script]
    if shell == "fish":
        return [exe, b"--no-config", b"-c", script]
    raise ValueError(shell)


def call(shell, body, env=None):
    """Source the hook file in a non-interactive shell, run body, return stdout.

    Raises AssertionError when the shell exits non-zero or writes to stderr.
    """
    script = _encode(f"source {HOOKS[shell]}; {body}")
    with tempfile.TemporaryDirectory() as tmp:
        proc = subprocess.run(
            _argv(shell, script),
            env=_merge(base_env(tmp), env),
            cwd=tmp,
            capture_output=True,
            timeout=30,
        )
    if proc.returncode != 0 or proc.stderr:
        raise AssertionError(
            f"{shell} exited {proc.returncode}\n"
            f"stderr: {proc.stderr!r}\nstdout: {proc.stdout!r}\nbody: {body!r}"
        )
    return proc.stdout


def quote(shell, arg):
    """Single-quote arg for shell."""
    if shell == "fish":
        return "'" + arg.replace("\\", "\\\\").replace("'", "\\'") + "'"
    return "'" + arg.replace("'", "'\\''") + "'"


def _invocation(shell, fn, args):
    return " ".join([fn] + [quote(shell, a) for a in args])


def reply(shell, fn, *args, env=None):
    """Call fn with args and return the value it left in $_rsp_reply."""
    body = _invocation(shell, fn, args) + "; printf '%s' \"$_rsp_reply\""
    return call(shell, body, env).decode("utf-8", "strict")


def status(shell, fn, *args, env=None):
    """Call fn with args and return its exit status."""
    var = "$status" if shell == "fish" else "$?"
    body = _invocation(shell, fn, args) + f"; printf '%s' {var}"
    return int(call(shell, body, env))


def b64(text):
    return base64.b64encode(text.encode("utf-8")).decode("ascii")


def osc(**pairs):
    body = ":".join(f"{k}={v}" for k, v in pairs.items())
    return b"\x1b]7501;" + body.encode("ascii") + b"\x1b\\"


# --- Interactive sessions -------------------------------------------------

PROMPT = b"RSPREADY> "
_DA1_QUERY = re.compile(rb"\x1b\[0?c")
_REPORT = re.compile(rb"\x1b\]7501;([^\x1b\x07]*)(?:\x1b\\|\x07)")


class Session:
    """An interactive shell on a pty, with the hook file sourced from its rc."""

    def __init__(self, shell, env=None, rc_before="", rc_after="", source_twice=False):
        self.shell = shell
        self._tmp = tempfile.TemporaryDirectory()
        home = Path(self._tmp.name)
        hook = f"source {HOOKS[shell]}\n"
        sources = hook * (2 if source_twice else 1)
        full_env = base_env(home)
        if shell == "zsh":
            (home / ".zshrc").write_bytes(_encode(
                f"{rc_before}\n{sources}{rc_after}\nPS1='RSPREADY> '\nRPS1=\n"))
            full_env["ZDOTDIR"] = str(home)
            argv = ["zsh", "-i"]
        elif shell == "bash":
            rc = home / ".bashrc"
            rc.write_bytes(_encode(
                f"{rc_before}\n{sources}{rc_after}\n"
                f"PS1='RSPREADY> '\nHISTFILE=$HOME/.hist\n"))
            full_env["BASH_SILENCE_DEPRECATION_WARNING"] = "1"
            argv = ["bash", "--noprofile", "--rcfile", str(rc), "-i"]
        elif shell == "fish":
            conf = home / ".config" / "fish"
            conf.mkdir(parents=True)
            (conf / "config.fish").write_bytes(_encode(
                f"set -g fish_greeting\n{rc_before}\n{sources}{rc_after}\n"
                "function fish_prompt; printf 'RSPREADY> '; end\n"
                "function fish_right_prompt; end\n"))
            full_env["XDG_CONFIG_HOME"] = str(home / ".config")
            full_env["XDG_DATA_HOME"] = str(home / ".data")
            argv = ["fish", "-i"]
        else:
            raise ValueError(shell)
        _merge(full_env, env)

        self._buf = bytearray()
        self._scanned = 0
        self._cond = threading.Condition()
        self._eof = False
        self.seen = 0

        pid, fd = pty.fork()
        if pid == 0:  # child
            try:
                os.chdir(home)
                os.execvpe(argv[0], argv, full_env)
            finally:
                os._exit(127)
        self.pid, self.fd = pid, fd
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        self._reader = threading.Thread(target=self._read, daemon=True)
        self._reader.start()
        try:
            self.wait_prompt()
        except Exception:
            self._kill()
            raise

    def _read(self):
        while True:
            try:
                data = os.read(self.fd, 65536)
            except OSError:
                data = b""
            with self._cond:
                if not data:
                    self._eof = True
                    self._cond.notify_all()
                    return
                self._buf += data
                # Answer Primary Device Attributes queries (fish 4 waits for one).
                start = max(0, self._scanned - 4)
                for m in _DA1_QUERY.finditer(self._buf, start):
                    if m.end() > self._scanned:
                        os.write(self.fd, b"\x1b[?62c")
                self._scanned = len(self._buf)
                self._cond.notify_all()

    @property
    def output(self):
        with self._cond:
            return bytes(self._buf)

    def _prompts(self):
        return self._buf.count(PROMPT)

    def _wait(self, predicate, timeout, what):
        deadline = time.monotonic() + timeout
        with self._cond:
            while not predicate():
                left = deadline - time.monotonic()
                if left <= 0 or self._eof:
                    raise AssertionError(
                        f"{self.shell}: timed out waiting for {what}\n"
                        f"output: {bytes(self._buf)!r}")
                self._cond.wait(left)

    def wait_prompt(self, n=1, timeout=10):
        target = self.seen + n
        self._wait(lambda: self._prompts() >= target, timeout, f"{n} prompt(s)")
        with self._cond:
            self.seen = self._prompts()

    def wait_exit(self, timeout=10):
        self._wait(lambda: self._eof, timeout, "the shell to exit")

    def wait_for(self, pattern, timeout=10):
        self._wait(lambda: pattern in self._buf, timeout, repr(pattern))

    def type(self, text):
        os.write(self.fd, _encode(text))

    def run(self, line, timeout=10):
        self.type(line + "\n")
        self.wait_prompt(1, timeout)

    def ctrl_c(self):
        os.write(self.fd, b"\x03")

    def _kill(self):
        try:
            os.kill(self.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            os.waitpid(self.pid, 0)
        except ChildProcessError:
            pass
        try:
            os.close(self.fd)
        except OSError:
            pass
        self._tmp.cleanup()

    def close(self):
        try:
            self.type("exit\n")
            self._wait(lambda: self._eof, 5, "exit")
        except (AssertionError, OSError):
            pass
        self._kill()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def reports(raw):
    """Every OSC 7501 report in raw, as a dict; msg is decoded to str."""
    out = []
    for m in _REPORT.finditer(raw):
        report = {}
        for pair in m.group(1).decode("ascii").split(":"):
            key, _, value = pair.partition("=")
            report[key] = value
        if "msg" in report:
            report["msg"] = base64.b64decode(report["msg"]).decode("utf-8")
        out.append(report)
    return out


def pairs(rs):
    """(state, app, msg) for each report, None for a missing key."""
    return [(r.get("state"), r.get("app"), r.get("msg")) for r in rs]


def strip_reports(raw):
    return _REPORT.sub(b"", raw)
