"""Test helpers: run the hook files' functions and parse OSC 7501 reports."""

import base64
import os
import shutil
import subprocess
import tempfile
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
    if shell == "zsh":
        return [b"zsh", b"-f", b"-c", script]
    if shell == "bash":
        return [b"bash", b"--norc", b"--noprofile", b"-c", script]
    if shell == "fish":
        return [b"fish", b"--no-config", b"-c", script]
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
