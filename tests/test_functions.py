"""The function contract every hook file implements, run against each shell."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import harness  # noqa: E402
from harness import b64, osc

PROGRAM = [("cargo build", "cargo"), ("  /usr/bin/make -j4", "make"),
           ("FOO=1 BAR=2 npm run x", "npm"), ("command claude", "claude"),
           ("env FOO=1 nohup ./run.sh", "run.sh"), ("env -i ls", "ls"),
           ("time cargo test", "cargo"), ("exec sudo ls", "sudo"),
           ("\\ls -la", "ls"), ("FOO=1", ""), ("", "")]
APP = [("cargo", "cargo"), ("cargo-nextest", "cargo-nextest"), ("g++", "g++"),
       ("build.sh", "build.sh"), ("", "shell"), ("[[", "shell"),
       ("a" * 32, "a" * 32), ("a" * 33, "shell"), ("café", "shell")]
TEXT = [("a\n  b\tc", "a b c"), ("  x  ", "x"), ("a\x1bb", "a b"),
        ("x" * 200, "x" * 200), ("x" * 201, "x" * 200 + "…"),
        ("é" * 150, "é" * 100 + "…"),          # é is 2 bytes: 100 fit in 200
        ("a\u0085b\u009fc", "a b c"),           # C1 controls
        ("café ✓ ", "café ✓"),                 # valid UTF-8 kept
        ("cat caf\udce9.txt", "cat caf?.txt"),  # Latin-1 byte
        ("a\udcc3", "a?"), ("\udced\udca0\udc80x", "???x"),  # truncated; surrogate
        ("\udcc0\udcafx", "??x"),               # overlong
        ("x" * 1100, "x" * 200 + "…")]
B64 = ["", "f", "fo", "foo", "ok · 4s", "é" * 100]   # expected: harness.b64(s)
ELAPSED = [(0, "0s"), (4200, "4s"), (59999, "59s"), (60000, "1m00s"),
           (65000, "1m05s"), (3599000, "59m59s"), (3600000, "1h00m"),
           (7380000, "2h03m")]
THRESHOLD = [(None, "2000"), ("2", "2000"), ("0.5", "500"), ("1.25", "1250"),
             ("0", "0"), ("10", "10000"), ("abc", "2000"), ("-1", "2000"), ("", "2000")]
SIGNAME = [("130", "SIGINT"), ("143", "SIGTERM"), ("137", "SIGKILL"),
           ("129", "SIGHUP"), ("200", "signal 72")]
FINAL = [
    ("0", "1500", "cargo", {}, osc(state="clear"), "0"),
    ("0", "4200", "cargo", {}, osc(state="done", app="cargo", msg=b64("ok · 4s")), "1"),
    ("0", "4200", "cargo", {"RSP_KEEP_SUCCESS": "0"}, osc(state="clear"), "0"),
    ("1", "12000", "make", {}, osc(state="error", app="make", msg=b64("exit 1 · 12s")), "1"),
    ("2", "3000", "make", {"RSP_KEEP_SUCCESS": "0"}, osc(state="error", app="make", msg=b64("exit 2 · 3s")), "1"),
    ("128", "3000", "x", {}, osc(state="error", app="x", msg=b64("exit 128 · 3s")), "1"),
    ("130", "3000", "sleep", {}, osc(state="idle", app="sleep", msg=b64("SIGINT · 3s")), "1"),
    ("1", "500", "x", {}, osc(state="clear"), "0"),
]


class Functions(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not harness.shells():
            raise AssertionError("no hook file has a shell installed to run it")

    def test_every_shell_is_tested(self):
        import shutil
        for sh, path in harness.HOOKS.items():
            self.assertTrue(path.exists(), path)
            if shutil.which(sh):
                self.assertIn(sh, harness.shells())

    def table(self, fn, rows):
        for sh in harness.shells():
            for arg, expected in rows:
                with self.subTest(sh, arg=arg):
                    self.assertEqual(harness.reply(sh, fn, str(arg)), expected)

    def test_program(self):
        self.table("_rsp_program", PROGRAM)

    def test_app(self):
        self.table("_rsp_app", APP)

    def test_text(self):
        self.table("_rsp_text", TEXT)

    def test_text_valid_utf8_needs_no_tools(self):
        # Valid UTF-8, the usual non-ASCII line, must not need a process.
        rows = [("café ✓ \u0085x", "café ✓ x"), ("é" * 150, "é" * 100 + "…"),
                ("日本語" * 30, "日本語" * 22 + "…")]
        for sh in harness.shells():
            for arg, expected in rows:
                with self.subTest(sh, arg=arg[:6]):
                    got = harness.reply(sh, "_rsp_text", arg,
                                        env={"PATH": "/nonexistent"})
                    self.assertEqual(got, expected)

    def test_b64(self):
        self.table("_rsp_b64", [(s, b64(s)) for s in B64])

    def test_elapsed(self):
        self.table("_rsp_elapsed", ELAPSED)

    def test_signame(self):
        self.table("_rsp_signame", SIGNAME)

    def test_threshold_ms(self):
        for sh in harness.shells():
            for value, expected in THRESHOLD:
                with self.subTest(sh, value=value):
                    got = harness.reply(sh, "_rsp_threshold_ms",
                                        env={"RSP_THRESHOLD": value})
                    self.assertEqual(got, expected)

    def test_text_c_locale(self):
        env = {"LANG": "C", "LC_ALL": "C"}
        for sh in harness.shells():
            if sh not in ("zsh", "bash"):
                continue
            for arg in ("é" * 150, "a" + "é" * 150):
                with self.subTest(sh, arg=arg[:3]):
                    got = harness.reply(sh, "_rsp_text", arg, env=env)  # strict UTF-8
                    self.assertTrue(got.endswith("…"))
                    self.assertLessEqual(len(got.encode("utf-8")), 203)

    def test_ignored(self):
        cases = [
            ({}, {"vim": 0, "claude": 0, "zsh": 0, "pi": 0, "cargo": 1, "": 1}),
            ({"RSP_IGNORE_EXTRA": "cargo make"}, {"cargo": 0, "vim": 0}),
            ({"RSP_IGNORE": "cargo"}, {"cargo": 0, "vim": 1}),
        ]
        for sh in harness.shells():
            for env, expected in cases:
                for name, code in expected.items():
                    with self.subTest(sh, env=env, name=name):
                        self.assertEqual(
                            harness.status(sh, "_rsp_ignored", name, env=env), code)

    def test_report_working(self):
        for sh in harness.shells():
            with self.subTest(sh):
                got = harness.call(sh, "_rsp_report_working 'cargo  build\n' cargo")
                self.assertEqual(
                    got, osc(state="working", app="cargo", msg=b64("cargo build")))

    def test_report_final(self):
        for sh in harness.shells():
            shown = "$_rsp_shown"
            for code, ms, app, env, expected, expected_shown in FINAL:
                with self.subTest(sh, code=code, ms=ms, env=env):
                    body = (f"_rsp_report_final {code} {ms} {app}; "
                            f"printf '|%s' \"{shown}\"")
                    got = harness.call(sh, body, env=env)
                    self.assertEqual(got, expected + b"|" + expected_shown.encode())


if __name__ == "__main__":
    unittest.main()
