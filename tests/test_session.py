"""Wiring tests: real interactive shells on a pty, with the hook file sourced."""

import sys
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import harness  # noqa: E402
from harness import Session, pairs, reports  # noqa: E402

T0 = {"RSP_THRESHOLD": "0"}
NOISE = (b"not found", b"unbound", b"bad ", b"error:")


def got(session):
    return pairs(reports(session.output))


def states(session):
    return [p[0] for p in got(session)]


class Base(unittest.TestCase):
    def assertQuiet(self, session):
        text = harness.strip_reports(session.output)
        for word in NOISE:
            self.assertNotIn(word, text)


class Generic(Base):
    def each(self, check, env=None, **kw):
        """Run check(session) in a fresh session of every shell."""
        for sh in harness.shells():
            with self.subTest(sh):
                with Session(sh, env=env, **kw) as s:
                    check(s)

    def test_slow_success(self):
        def check(s):
            s.run("true")
            ps = got(s)
            self.assertEqual(len(ps), 2, ps)
            self.assertEqual(ps[0], ("working", "true", "true"))
            state, app, msg = ps[1]
            self.assertEqual((state, app), ("done", "true"))
            self.assertTrue(msg.startswith("ok · ") and msg.endswith("s"), msg)
        self.each(check, T0)

    def test_fast_is_cleared(self):
        def check(s):
            s.run("true")
            self.assertEqual(got(s), [("working", "true", "true"),
                                      ("clear", None, None)])
        self.each(check, {"RSP_THRESHOLD": "60"})

    def test_keep_success_off(self):
        def check(s):
            s.run("true")
            self.assertEqual(got(s), [("working", "true", "true"),
                                      ("clear", None, None)])
        self.each(check, {**T0, "RSP_KEEP_SUCCESS": "0"})

    def test_failure(self):
        def check(s):
            s.run("false")
            ps = got(s)
            self.assertEqual(len(ps), 2, ps)
            self.assertEqual(ps[0], ("working", "false", "false"))
            state, app, msg = ps[1]
            self.assertEqual((state, app), ("error", "false"))
            self.assertTrue(msg.startswith("exit 1 · ") and msg.endswith("s"), msg)
        self.each(check, T0)

    def test_ctrl_c(self):
        def check(s):
            s.type("sleep 30\n")
            s.wait_for(b"state=working")
            time.sleep(0.3)
            s.ctrl_c()
            s.wait_prompt()
            ps = got(s)
            self.assertTrue(ps, ps)
            state, app, msg = ps[-1]
            self.assertEqual((state, app), ("idle", "sleep"))
            self.assertTrue(msg.startswith("SIGINT · "), msg)
        self.each(check, T0)

    def test_ignored_reports_nothing(self):
        def check(s):
            s.run("sleep 0")
            self.assertEqual(got(s), [])
        self.each(check, {**T0, "RSP_IGNORE_EXTRA": "sleep"})

    def test_ignored_clears_previous_result(self):
        def check(s):
            s.run("false")
            s.run("sleep 0")
            self.assertEqual(states(s), ["working", "error", "clear"])
            self.assertEqual(got(s)[-1], ("clear", None, None))
        self.each(check, {**T0, "RSP_IGNORE_EXTRA": "sleep"})

    def test_pipeline_reports_once(self):
        def check(s):
            s.run("echo hi | cat")
            ps = got(s)
            self.assertEqual(states(s), ["working", "done"])
            self.assertEqual(ps[0], ("working", "echo", "echo hi | cat"))
            self.assertEqual(ps[1][1], "echo")
        self.each(check, T0)

    def test_typeahead_keeps_order(self):
        def check(s):
            s.type("false\nfalse\ntrue\n")
            s.wait_prompt(3)
            self.assertEqual(states(s), ["working", "error", "working",
                                         "error", "working", "done"])
        self.each(check, T0)

    def test_empty_line(self):
        def check(s):
            s.run("")
            self.assertEqual(got(s), [])
        self.each(check, T0)

    def test_multiline_is_one_line(self):
        def check(s):
            s.type("echo a \\\n")
            s.type("b\n")
            s.wait_prompt()
            working = [p for p in got(s) if p[0] == "working"]
            self.assertEqual(len(working), 1, got(s))
            msg = working[0][2]
            self.assertNotIn("\n", msg)
            self.assertTrue(msg.startswith("echo a"), msg)
        self.each(check, T0)

    def test_inert_outside_rex(self):
        def check(s):
            s.run("false")
            self.assertEqual(got(s), [])
        self.each(check, {**T0, "REX_BLOCK": None})

    def test_inert_in_tmux(self):
        def check(s):
            s.run("false")
            self.assertEqual(got(s), [])
        self.each(check, {**T0, "TMUX": "/tmp/x,1,0"})

    def test_inert_in_herdr(self):
        def check(s):
            s.run("false")
            self.assertEqual(got(s), [])
        self.each(check, {**T0, "HERDR_PANE_ID": "p1"})

    def test_source_twice(self):
        def check(s):
            s.run("false")
            self.assertEqual(len(got(s)), 2, got(s))
        self.each(check, T0, source_twice=True)

    def test_resourcing_keeps_final_report(self):
        def check(s):
            s.run(f"source {harness.HOOKS[s.shell]}")
            self.assertEqual(states(s), ["working", "done"])
        self.each(check, T0)

    def test_no_stderr_noise(self):
        def check(s):
            s.run("false")
            self.assertQuiet(s)
        self.each(check, T0)


@unittest.skipUnless("zsh" in harness.shells(), "zsh hook or zsh missing")
class Zsh(Base):
    def test_alias_reaches_ignore_list(self):
        with Session("zsh", env={**T0, "RSP_IGNORE_EXTRA": "sleep"},
                     rc_before="alias zz='FOO=1 command sleep'") as s:
            s.run("zz 0")
            self.assertEqual(got(s), [])

    def test_precmd_hook_before_ours_keeps_exit_code(self):
        rc = "autoload -Uz add-zsh-hook; _x() { true }; add-zsh-hook precmd _x"
        with Session("zsh", env=T0, rc_before=rc) as s:
            s.run("false")
            self.assertEqual(states(s)[-1], "error")

    def test_user_options(self):
        with Session("zsh", env=T0,
                     rc_before="setopt KSH_ARRAYS SH_WORD_SPLIT NO_UNSET") as s:
            s.run("false")
            s.run("true")
            self.assertEqual(states(s), ["working", "error", "working", "done"])
            self.assertQuiet(s)


SHIM = (Path(__file__).resolve().parent / "fixtures" / "bash_preexec_shim.bash").read_text()


def bash_version():
    import subprocess
    out = subprocess.run(["bash", "-c", "echo ${BASH_VERSINFO[0]} ${BASH_VERSINFO[1]}"],
                         capture_output=True, text=True).stdout.split()
    return tuple(int(x) for x in out)


@unittest.skipUnless("bash" in harness.shells(), "bash hook or bash missing")
class Bash(Base):
    def test_alias_reaches_ignore_list(self):
        with Session("bash", env={**T0, "RSP_IGNORE_EXTRA": "sleep"},
                     rc_before="shopt -s expand_aliases; alias zz='FOO=1 command sleep'") as s:
            s.run("zz 0")
            self.assertEqual(got(s), [])

    def test_existing_debug_trap_left_alone(self):
        with Session("bash", env=T0, rc_before="trap ': user-trap' DEBUG") as s:
            s.run("false")
            s.run("trap -p DEBUG")
            self.assertEqual(got(s), [])
            self.assertIn(b"user-trap", harness.strip_reports(s.output))

    def test_bash_preexec_used(self):
        with Session("bash", env=T0, rc_before=SHIM) as s:
            s.run("false")
            s.run("echo hi | cat")
            self.assertEqual(states(s), ["working", "error", "working", "done"])

    def test_prompt_command_kept(self):
        with Session("bash", env=T0, rc_before="PROMPT_COMMAND='true'") as s:
            s.run("false")
            self.assertEqual(states(s)[-1:], ["error"])

    def test_set_u(self):
        with Session("bash", env=T0, rc_after="set -u") as s:
            s.run("false")
            s.run("")
            s.run("true")
            self.assertEqual(states(s), ["working", "error", "working", "done"])
            self.assertNotIn(b"unbound variable", harness.strip_reports(s.output))

    @unittest.skipUnless(bash_version() >= (5, 1), "PROMPT_COMMAND arrays need bash 5.1")
    def test_prompt_command_array(self):
        with Session("bash", env=T0, rc_before="PROMPT_COMMAND=(true true)") as s:
            s.run("false")
            s.run("")
            self.assertEqual(states(s), ["working", "error"])


@unittest.skipUnless("fish" in harness.shells(), "fish hook or fish missing")
class Fish(Base):
    def test_postexec_handler_before_ours_keeps_exit_code(self):
        rc = "function _x --on-event fish_postexec; true; end"
        with Session("fish", env=T0, rc_before=rc) as s:
            s.run("false")
            self.assertEqual(states(s)[-1:], ["error"])

    def test_cmd_duration_drives_threshold(self):
        with Session("fish", env={"RSP_THRESHOLD": "1"}) as s:
            s.run("sleep 1.3")
            self.assertEqual(got(s)[-1], ("done", "sleep", "ok · 1s"))
            s.run("true")
            self.assertEqual(states(s)[-1:], ["clear"])


if __name__ == "__main__":
    unittest.main()
