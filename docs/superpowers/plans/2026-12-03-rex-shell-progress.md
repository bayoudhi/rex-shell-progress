# rex-shell-progress Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Shell hooks for zsh, bash and fish that report each command to Rex over OSC 7501, so a slow command shows Rex's spinner on a tab you have left and leaves a done/error/idle marker when it ends.

**Architecture:** One self-contained file per shell under `shell/`. Each defines the same set of small `_rsp_*` functions (parse the program name, sanitize text, base64, format elapsed, build reports) and thin hooks that call them before and after every command. Reports are printed by the shell itself, from its hooks, to its own stdout (the terminal). No compiled code, no background process. Tests are Python 3 stdlib `unittest`: function-level tests call each shell's functions directly, session tests drive real interactive shells on a pty and parse the OSC 7501 sequences they print.

**Tech Stack:** zsh ≥ 5.0, bash ≥ 3.2, fish ≥ 3.1; Python 3.8+ stdlib (`unittest`, `pty`, `subprocess`, `base64`) for tests.

**Spec:** `docs/superpowers/specs/2026-12-03-rex-shell-progress-design.md`

## Global Constraints

- Repo root: `~/Projects/bayoudhi/rex-shell-progress`, branch `main`, no remote. Do not push.
- Commit messages: conventional style (`feat:`, `test:`, `docs:`), ending with the line `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Activation: a hook file does anything only when `REX_BLOCK` is non-empty AND `TMUX` is empty AND `HERDR_PANE_ID` is empty. Otherwise sourcing it returns at once and defines nothing.
- Functions are always defined once activated; hooks are installed only in interactive shells (zsh `[[ -o interactive ]]`, bash `[[ $- == *i* ]]`, fish `status is-interactive`).
- Sourcing a file twice installs its hooks once (guard variable `_rsp_loaded`).
- Every name the files define starts with `_rsp_`. Functions that compute a value set the global `_rsp_reply` instead of printing it, so zsh and bash never need `$(...)`.
- No fork or exec in zsh's or bash's per-command path, with two allowed exceptions: bash's DEBUG-trap path may run `$(HISTTIMEFORMAT= history 1)` to read the typed line, and `_rsp_signame` may fork (it only runs for a signal-killed slow command). fish may fork `base64` and `kill`.
- The hooks never write to stderr and never print anything except reports.
- Report bytes: `ESC ] 7501 ; <pairs> ESC \` (`\x1b]7501;` … `\x1b\\`). Pairs joined by `:`, in this key order: `state`, `app`, `msg`. A clear is exactly `\x1b]7501;state=clear\x1b\\`.
- `app` is the program's basename if it matches `^[A-Za-z0-9_.+-]{1,32}$`, else `shell`.
- `msg` is standard base64 (with padding, no newlines) of UTF-8 text.
- Messages (U+00B7 `·` with one space either side): success `ok · <E>`, failure `exit <N> · <E>`, signal `<SIGNAME> · <E>` (e.g. `SIGINT · 3s`; unknown signal number → `signal <N> · <E>`).
- Elapsed `<E>` from whole milliseconds, floored: under 60 s `Ns`; under 1 h `MmSSs` (e.g. `1m05s`); else `HhMMm` (e.g. `2h03m`).
- Exit-code mapping: elapsed < threshold → clear (whatever the code); 0 → `done` (or clear when `RSP_KEEP_SUCCESS=0`); 1–128 → `error`; > 128 → `idle`.
- Settings, read at each command: `RSP_THRESHOLD` (seconds, integer or decimal, default `2`; empty, non-numeric or negative → default), `RSP_IGNORE` (space-separated, replaces the defaults), `RSP_IGNORE_EXTRA` (space-separated, added), `RSP_KEEP_SUCCESS` (`0` clears successes).
- Default ignore list, exactly: `vim nvim vi less more man ssh mosh top htop btop tmux zellij watch zsh bash sh fish claude codex opencode droid gemini pi`.
- Program name: the first word of the command line that is not a `NAME=value` assignment (`^[A-Za-z_][A-Za-z0-9_]*=`) and not one of the wrappers `command builtin exec env nohup time`; words starting with `-` directly after a wrapper are skipped too; a leading `\` is dropped; then the basename (text after the last `/`).
- Message text: only the first 1024 bytes of the line are used. Every C0 control byte (0x00–0x1F), DEL (0x7F) and C1 control (U+0080–U+009F, the UTF-8 pairs `C2 80`–`C2 9F`) becomes a space; every byte that is not part of a valid UTF-8 sequence (RFC 3629: no overlong forms, no surrogates `ED A0`–`ED BF`, nothing above U+10FFFF, no truncated sequence) becomes `?`. Then runs of spaces collapse to one, leading/trailing spaces are trimmed; if the result is longer than 200 bytes it is cut to at most 200 bytes on a UTF-8 character boundary and `…` (U+2026) is appended. Byte-based in every locale (zsh: `setopt localoptions nomultibyte`; bash: `local LC_ALL=C`). Rex discards the whole report when the decoded `msg` has a control character (C0, DEL or C1) or is not valid UTF-8 (verified on preview.25, 2026-12-04). A line of printable ASCII only should skip the per-byte work.
- Clock: zsh `zsh/datetime` `EPOCHREALTIME`; bash `EPOCHREALTIME` when set (bash ≥ 5), else `SECONDS * 1000` (whole seconds; documented); fish `$CMD_DURATION` in `fish_postexec`.
- zsh: every function starts with `emulate -L zsh`.
- bash: everything must work under `set -u` (use `${var-}`), and must not install a DEBUG trap when one already exists (stay inert instead).

## Review Focus

1. **bash ≥ 5.1 with `PROMPT_COMMAND` as an array.** Wrapping only element 0 would leave later elements running after `_rsp_precmd` re-arms, firing a bogus `working` at every prompt. Expected: still one report pair per command. Test in Task 3 (skipped below bash 5.1).
2. **zsh users with unusual options** (`KSH_ARRAYS`, `SH_WORD_SPLIT`, `NO_UNSET`). Expected: identical reports, nothing on stderr. Test in Task 2.
3. **bash users with `set -u` in their rc.** Expected: identical reports, no "unbound variable" at any prompt. Test in Task 3.
4. **Command lines Rex would refuse**: non-ASCII text in a C locale (`LC_ALL=C`), where a cut can land inside a multi-byte character; a Latin-1 file name such as `cat caf\xe9.txt`; a pasted C1 control. Rex drops the whole report for any of them, so the tab would show nothing. Expected: decoded `msg` is valid UTF-8, has no control character, and is at most 203 bytes. Test in Task 1 (zsh), and the same tables cover bash in Task 3 and fish in Task 4.
5. **Typeahead**: several commands typed before the first finishes. Expected: reports come out as one working/final pair per command, in order. Test in Task 2, which runs for every shell.

---

## File Structure

| File | Responsibility |
|---|---|
| `shell/rex-shell-progress.zsh` | zsh: activation, `_rsp_*` functions, `preexec`/`precmd` hooks |
| `shell/rex-shell-progress.bash` | bash: same functions; DEBUG trap + `PROMPT_COMMAND`, or bash-preexec |
| `shell/rex-shell-progress.fish` | fish: same functions; `fish_preexec`/`fish_postexec` handlers |
| `tests/harness.py` | runs shell functions non-interactively; drives interactive shells on a pty; parses OSC 7501 |
| `tests/test_functions.py` | the function contract, one table run against every shell |
| `tests/test_session.py` | wiring tests on real interactive shells |
| `tests/fixtures/bash_preexec_shim.bash` | minimal stand-in for bash-preexec |
| `README.md`, `LICENSE`, `.gitignore` | docs, MIT licence, `__pycache__/` |

Run all tests: `python3 -m unittest discover -s tests -v` from the repo root.

---

### Task 1: Repo, function harness, zsh functions

**Files:**
- Create: `.gitignore`, `tests/harness.py`, `tests/test_functions.py`, `shell/rex-shell-progress.zsh`
- Commit also: the existing `docs/superpowers/specs/…-design.md` and this plan

**Interfaces:**
- Produces (`tests/harness.py`):
  - `ROOT: Path`; `HOOKS: dict[str, Path]` mapping `"zsh"|"bash"|"fish"` to `ROOT/"shell"/f"rex-shell-progress.{shell}"`.
  - `shells() -> list[str]`: shells whose hook file exists and whose binary is on `PATH`, in order zsh, bash, fish.
  - `base_env(tmp: Path) -> dict[str, str]`: built from scratch, not from `os.environ`: `PATH`, `HOME=tmp`, `TERM=xterm-256color`, `LANG=en_US.UTF-8`, `REX_BLOCK=block:test`.
  - `call(shell, body: str, env: dict[str, str | None] | None = None) -> bytes`: runs `zsh -f -c` / `bash --norc --noprofile -c` / `fish --no-config -c` with script `source <hook>; <body>`, env = `base_env` updated by `env` (a `None` value removes the key). Fails the test if the exit code is non-zero or stderr is non-empty. Returns stdout.
  - `reply(shell, fn: str, *args: str, env=None) -> str`: calls `fn` with each arg single-quoted for that shell (zsh/bash: `'` → `'\''`; fish: `\` → `\\`, `'` → `\'`), then prints `$_rsp_reply`; returns it decoded as strict UTF-8 (invalid output fails the test).
  - Scripts are written as bytes with `str.encode("utf-8", "surrogateescape")`, so `"\udce9"` in a test string stands for the raw byte 0xE9.
  - `status(shell, fn, *args, env=None) -> int`: calls `fn` and returns its exit status (`$?`, fish `$status`).
  - `b64(text: str) -> str` and `osc(**pairs: str) -> bytes` (keyword order preserved).
- Produces (zsh, same names in bash and fish later): `_rsp_program LINE`, `_rsp_app NAME`, `_rsp_text LINE`, `_rsp_b64 TEXT`, `_rsp_elapsed MS`, `_rsp_threshold_ms`, `_rsp_signame CODE` → `_rsp_reply`; `_rsp_ignored NAME` → status 0 when ignored, 1 otherwise; `_rsp_report_working LINE APP`, `_rsp_report_final CODE MS APP`, `_rsp_report_clear` → print to stdout; `_rsp_report_final` and `_rsp_report_clear` set `_rsp_shown` to `1` after printing done/error/idle and `0` after printing a clear.

- [ ] **Step 1: Create the repo**

```bash
cd ~/Projects/bayoudhi/rex-shell-progress && git init -b main && printf '__pycache__/\n' > .gitignore
```

- [ ] **Step 2: Write `tests/harness.py`** with the interface above (no session code yet).

- [ ] **Step 3: Write `tests/test_functions.py`**: one `unittest.TestCase` class; each test loops `for sh in harness.shells(): with self.subTest(sh)`. Fail `setUpClass` if `shells()` is empty. Tests and exact cases:

```python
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
```

  - `test_program`, `test_app`, `test_text`, `test_b64`, `test_elapsed`, `test_signame`: `reply(sh, fn, arg) == expected`.
  - `test_threshold_ms`: `reply(sh, "_rsp_threshold_ms", env={"RSP_THRESHOLD": v}) == expected` (`None` removes the key).
  - `test_text_c_locale` (Review Focus 4, zsh and bash only): with `env={"LANG": "C", "LC_ALL": "C"}`, `_rsp_text` of `"é" * 150` and of `"a" + "é" * 150` decodes as valid UTF-8, ends with `…`, and is at most 203 bytes.
  - `test_ignored`: `status(sh, "_rsp_ignored", n)` is 0 for `vim`, `claude`, `zsh`, `pi`; 1 for `cargo` and `""`; with `RSP_IGNORE_EXTRA="cargo make"`: 0 for `cargo` and `vim`; with `RSP_IGNORE="cargo"`: 0 for `cargo`, 1 for `vim`.
  - `test_report_working`: `call(sh, "_rsp_report_working 'cargo  build\n' cargo")` (real newline in the arg) `== osc(state="working", app="cargo", msg=b64("cargo build"))`.
  - `test_report_final`: each row `(code, ms, app, env) → expected bytes, expected _rsp_shown`, with the body `_rsp_report_final C M A; printf '|%s' "$_rsp_shown"` (fish: `$_rsp_shown`):

```python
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
```

- [ ] **Step 4: Run the tests and see them fail**

Run: `python3 -m unittest tests.test_functions -v`
Expected: `setUpClass` fails, because no hook file exists yet.

- [ ] **Step 5: Write `shell/rex-shell-progress.zsh`**: the activation check, a `_rsp_loaded` guard, and the functions above (no hooks yet). Notes:
  - `_rsp_b64`: pure zsh encoder over bytes (`setopt localoptions nomultibyte`), no `base64` process.
  - `_rsp_signame`: may use `$signals` (no fork). Code − 128 indexes it; out of range → `signal N`.
  - `_rsp_threshold_ms`: string parsing into integer milliseconds, no floating point.

- [ ] **Step 6: Run the tests and see them pass**

Run: `python3 -m unittest tests.test_functions -v`
Expected: every test passes for `zsh` (bash and fish are not in `shells()` yet).

- [ ] **Step 7: Commit**

```bash
git add .gitignore docs shell/rex-shell-progress.zsh tests/harness.py tests/test_functions.py
git commit -m "feat: zsh report functions with shared function tests"
```

---

### Task 2: Session harness and zsh hooks

**Files:**
- Modify: `tests/harness.py`, `shell/rex-shell-progress.zsh`
- Create: `tests/test_session.py`

**Interfaces:**
- Consumes: Task 1's harness and zsh functions.
- Produces (`tests/harness.py`):
  - `PROMPT = b"RSPREADY> "`.
  - `class Session` (a context manager): `__init__(shell, env=None, rc_before="", rc_after="", source_twice=False)`. Writes an rc into a temp `HOME`: `rc_before`, then `source <hook>` (twice if asked), then `rc_after`, then the prompt setup. zsh: `ZDOTDIR=$HOME`, `.zshrc` sets `PS1='RSPREADY> '`, runs `zsh -i`. bash: `bash --noprofile --rcfile <rc> -i`, rc sets `PS1='RSPREADY> '` and `HISTFILE=$HOME/.hist`. fish: `XDG_CONFIG_HOME=$HOME/.config`, `XDG_DATA_HOME=$HOME/.data`, `config.fish` sets `fish_greeting` empty and `function fish_prompt; printf 'RSPREADY> '; end`, runs `fish -i`. Spawns with `pty.fork()`, env = `base_env` + `env`. Waits for the first prompt.
  - Reader: reads all pty output into a buffer. If it sees a Primary Device Attributes query `\x1b[c` or `\x1b[0c`, it answers `\x1b[?62c` (fish 4 waits for one).
  - `run(line: str, timeout=10)`: writes `line + "\n"`, waits until the prompt count goes up by one.
  - `type(text: str)`: raw write, no wait. `wait_prompt(n=1, timeout=10)`. `wait_for(pattern: bytes, timeout=10)`. `ctrl_c()`: writes `\x03`.
  - `output -> bytes`; `close()` writes `exit\n`, waits for EOF (kills after 5 s); `__exit__` calls it.
  - `reports(raw: bytes) -> list[dict[str, str]]`: every `\x1b]7501;<body>` ended by `\x1b\\` or `\x07`, split into pairs; `msg` is base64-decoded to `str`.
  - `pairs(rs) -> list[tuple]`: `(state, app, msg)` for each report, `None` for missing keys.
- Produces (zsh): `_rsp_now_ms` → `_rsp_reply`; hooks `_rsp_preexec` (zsh passes `$1` typed, `$2` expanded) and `_rsp_precmd`, installed with `add-zsh-hook`. Hook state: `_rsp_start` (ms; empty = not tracking), `_rsp_cur_app`.

Hook behaviour (same in every shell):
- preexec: program = `_rsp_program` of the expanded form (zsh `${2:-$1}`). If `_rsp_ignored`: when `_rsp_shown` is 1, `_rsp_report_clear`; set `_rsp_start` empty; stop. Otherwise `_rsp_app` it into `_rsp_cur_app`, `_rsp_report_working` with the typed line (zsh `$1`), and set `_rsp_start` from `_rsp_now_ms`.
- precmd: save `$?` in its first statement. If `_rsp_start` is empty, stop. Otherwise `_rsp_report_final code (now − start) _rsp_cur_app`, then empty `_rsp_start`.

- [ ] **Step 1: Add `Session`, `reports`, `pairs` to `tests/harness.py`.**

- [ ] **Step 2: Write `tests/test_session.py`.** `class Generic` loops `harness.shells()` with `subTest`. `T0 = {"RSP_THRESHOLD": "0"}`. Each test, with its env, what it types, and the expected `pairs(reports(s.output))`:

| Test | env / setup | typed | expected |
|---|---|---|---|
| `test_slow_success` | `T0` | `run("true")` | `[("working","true","true"), ("done","true",ok)]`, where `ok` starts with `"ok · "` and ends with `"s"` |
| `test_fast_is_cleared` | `RSP_THRESHOLD=60` | `run("true")` | `[("working","true","true"), ("clear",None,None)]` |
| `test_keep_success_off` | `T0` + `RSP_KEEP_SUCCESS=0` | `run("true")` | `[working…, ("clear",None,None)]` |
| `test_failure` | `T0` | `run("false")` | `[("working","false","false"), ("error","false", "exit 1 · …s")]` |
| `test_ctrl_c` | `T0` | `type("sleep 30\n")`; `wait_for(b"state=working")`; sleep 0.3 s; `ctrl_c()`; `wait_prompt()` | last pair is `("idle","sleep", msg)` with msg starting `"SIGINT · "` |
| `test_ignored_reports_nothing` | `T0` + `RSP_IGNORE_EXTRA=sleep` | `run("sleep 0")` | `[]` |
| `test_ignored_clears_previous_result` | `T0` + `RSP_IGNORE_EXTRA=sleep` | `run("false")`; `run("sleep 0")` | `[working, error, ("clear",None,None)]` |
| `test_pipeline_reports_once` | `T0` | `run("echo hi | cat")` | exactly one `working`, msg `"echo hi | cat"`, app `echo`; then `done` |
| `test_typeahead_keeps_order` (Review Focus 5) | `T0` | `type("false\nfalse\ntrue\n")`; `wait_prompt(3)` | states `working,error,working,error,working,done` |
| `test_empty_line` | `T0` | `run("")` | `[]` |
| `test_multiline_is_one_line` | `T0` | `type("echo a \\\n")`, `type("b\n")`, `wait_prompt()` | one `working` whose msg has no `\n` and starts with `"echo a"` |
| `test_inert_outside_rex` | `T0` + `REX_BLOCK=None` | `run("false")` | `[]` |
| `test_inert_in_tmux` | `T0` + `TMUX=/tmp/x,1,0` | `run("false")` | `[]` |
| `test_inert_in_herdr` | `T0` + `HERDR_PANE_ID=p1` | `run("false")` | `[]` |
| `test_source_twice` | `T0`, `source_twice=True` | `run("false")` | exactly 2 reports |
| `test_no_stderr_noise` | `T0` | `run("false")` | output with its OSC 7501 sequences removed (base64 can spell anything) contains none of `b"not found"`, `b"unbound"`, `b"bad "`, `b"error:"` |

  `class Zsh` (skipped unless `"zsh" in harness.shells()`):
  - `test_alias_reaches_ignore_list`: `T0` + `RSP_IGNORE_EXTRA=sleep`, `rc_before="alias zz='FOO=1 command sleep'"`, `run("zz 0")` → `[]`.
  - `test_precmd_hook_before_ours_keeps_exit_code`: `rc_before="autoload -Uz add-zsh-hook; _x() { true }; add-zsh-hook precmd _x"`, `T0`, `run("false")` → last state `error`.
  - `test_user_options` (Review Focus 2): `rc_before="setopt KSH_ARRAYS SH_WORD_SPLIT NO_UNSET"`, `T0`, `run("false")`; `run("true")` → states `working,error,working,done`, and `test_no_stderr_noise`'s check passes.

- [ ] **Step 3: Run the tests and see them fail**

Run: `python3 -m unittest tests.test_session -v`
Expected: zsh subtests fail with `[]` reports, because no hooks are installed yet.

- [ ] **Step 4: Add `_rsp_now_ms`, `_rsp_preexec`, `_rsp_precmd` to the zsh file,** and install the hooks under the interactive check and the `_rsp_loaded` guard.

- [ ] **Step 5: Run all the tests and see them pass**

Run: `python3 -m unittest discover -s tests -v`
Expected: all pass for zsh.

- [ ] **Step 6: Commit**

```bash
git add shell/rex-shell-progress.zsh tests/harness.py tests/test_session.py
git commit -m "feat: zsh hooks report commands to Rex"
```

---

### Task 3: bash

**Files:**
- Create: `shell/rex-shell-progress.bash`, `tests/fixtures/bash_preexec_shim.bash`
- Modify: `tests/test_session.py` (add `class Bash`)

**Interfaces:**
- Consumes: the function contract (Task 1) and the hook behaviour (Task 2). The shared tables pick up bash automatically once the file exists.
- Produces (bash): all the Task 1 functions plus `_rsp_now_ms`; `_rsp_preexec LINE NAME_SOURCE` (`NAME_SOURCE` is what `_rsp_program` parses: `$BASH_COMMAND` on the DEBUG path, `LINE` under bash-preexec); `_rsp_capture` (sets `_rsp_status=$?` and `_rsp_armed=0`); `_rsp_precmd` (finishes from `_rsp_status`, then `_rsp_armed=1`); `_rsp_debug_trap`.

Installation rules:
- If `declare -p preexec_functions` succeeds (bash-preexec is loaded): append `_rsp_preexec` to `preexec_functions` and set `precmd_functions=(_rsp_capture "${precmd_functions[@]}" _rsp_precmd)`. Do not touch the DEBUG trap.
- Else if `trap -p DEBUG` is empty: `trap '_rsp_debug_trap' DEBUG`. If `declare -p PROMPT_COMMAND` shows an array: `PROMPT_COMMAND=(_rsp_capture "${PROMPT_COMMAND[@]}" _rsp_precmd)`. Otherwise `PROMPT_COMMAND="_rsp_capture${PROMPT_COMMAND:+;$PROMPT_COMMAND};_rsp_precmd"`.
- Else (someone else owns DEBUG, without bash-preexec): install nothing.
- `_rsp_debug_trap`: read `$BASH_COMMAND` first. Return unless `_rsp_armed` is 1. Return, still armed, when the command is `_rsp_capture` (an empty line runs `PROMPT_COMMAND` straight away). Otherwise disarm, read the typed line from `history 1` (strip the index; fall back to `$BASH_COMMAND`), and call `_rsp_preexec "$line" "$BASH_COMMAND"`.
- `_rsp_armed` starts at 1.

- [ ] **Step 1: Write `tests/fixtures/bash_preexec_shim.bash`.** It sets `preexec_functions=()` and `precmd_functions=()`, and a DEBUG trap that, while armed, disarms and calls each preexec function with the typed line from `history 1`. Its `PROMPT_COMMAND='__bp_precmd'` runs each precmd function after restoring `$?` with `__bp_set_ret_value`, then re-arms.

- [ ] **Step 2: Add `class Bash` to `tests/test_session.py`** (skipped unless `"bash" in harness.shells()`):
  - `test_alias_reaches_ignore_list`: `rc_before="shopt -s expand_aliases; alias zz='FOO=1 command sleep'"`, `T0` + `RSP_IGNORE_EXTRA=sleep`, `run("zz 0")` → `[]`.
  - `test_existing_debug_trap_left_alone`: `rc_before="trap ': user-trap' DEBUG"`, `T0`, `run("false")`, `run("trap -p DEBUG")` → no reports, and the output contains `user-trap`.
  - `test_bash_preexec_used`: `rc_before=<shim file contents>`, `T0`, `run("false")`, `run("echo hi | cat")` → states `working,error,working,done`, exactly 2 `working`.
  - `test_prompt_command_kept`: `rc_before="PROMPT_COMMAND='true'"`, `T0`, `run("false")` → last state `error`.
  - `test_set_u` (Review Focus 3): `rc_after="set -u"`, `T0`, `run("false")`, `run("")`, `run("true")` → states `working,error,working,done`, and the output has no `unbound variable`.
  - `test_prompt_command_array` (Review Focus 1; skip unless `bash -c 'echo ${BASH_VERSINFO[0]}${BASH_VERSINFO[1]}'` ≥ 51): `rc_before="PROMPT_COMMAND=(true true)"`, `T0`, `run("false")`, `run("")` → states exactly `working,error`.
  - Also run the C-locale text test from Task 1 for bash. It is already in the shared table; check it isn't skipped.

- [ ] **Step 3: Run the tests and see bash fail**

Run: `python3 -m unittest discover -s tests -v`
Expected: the bash subtests fail (the file is missing, then the functions are missing). zsh is still green.

- [ ] **Step 4: Write `shell/rex-shell-progress.bash`.** It must run on bash 3.2: no associative arrays, no `${var,,}`, `printf -v` is fine. Byte-level work runs under `local LC_ALL=C`. `_rsp_signame` may use `$(kill -l N 2>/dev/null)`.

- [ ] **Step 5: Run all the tests and see them pass**

Run: `python3 -m unittest discover -s tests -v`
Expected: all pass for zsh and bash. Only `test_prompt_command_array` is skipped, on bash 3.2.

- [ ] **Step 6: Commit**

```bash
git add shell/rex-shell-progress.bash tests/fixtures tests/test_session.py
git commit -m "feat: bash hooks, with bash-preexec support"
```

---

### Task 4: fish

**Files:**
- Create: `shell/rex-shell-progress.fish`
- Modify: `tests/test_session.py` (add `class Fish`)

**Interfaces:**
- Consumes: the function contract (Task 1) and the hook behaviour (Task 2).
- Produces (fish): the Task 1 functions, using `set -g _rsp_reply` and `set -g _rsp_shown`; `_rsp_preexec --on-event fish_preexec` (program and msg both come from `$argv[1]`); `_rsp_postexec --on-event fish_postexec` (`set -l code $status` first; elapsed = `$CMD_DURATION`). Event handlers are defined only when `status is-interactive`.
- `_rsp_b64` pipes to `base64` and joins its lines with `string join ''`. `_rsp_signame` uses `kill -l N`. `_rsp_text` works on bytes as well. If fish's `string` cannot cut on a byte boundary, use `printf '%s' … | head -c` plus a UTF-8 boundary back-off. fish keeps invalid bytes in its own internal encoding, so the C1 and invalid-UTF-8 rows may need the bytes from a fork (for example `od -An -v -tu1`); use only tools found on stock macOS and Linux (no python, no perl), and keep the ASCII fast path fork-free apart from `base64`. Forks are allowed in fish.

- [ ] **Step 1: Add `class Fish`** (skipped unless `"fish" in harness.shells()`):
  - `test_postexec_handler_before_ours_keeps_exit_code`: `rc_before="function _x --on-event fish_postexec; true; end"`, `T0`, `run("false")` → last state `error`.
  - `test_cmd_duration_drives_threshold`: `RSP_THRESHOLD=1`, `run("sleep 1.3")` → last state `done`, with msg `"ok · 1s"`; `run("true")` → last state `clear`.

- [ ] **Step 2: Run the tests and see fish fail**

Run: `python3 -m unittest discover -s tests -v`
Expected: the fish subtests fail. zsh and bash are still green.

- [ ] **Step 3: Write `shell/rex-shell-progress.fish`.**

- [ ] **Step 4: Run all the tests and see them pass**

Run: `python3 -m unittest discover -s tests -v`
Expected: all pass for zsh, bash and fish. If fish reports something other than `$status` 130 for Ctrl+C, map it to the same `idle`/`SIGINT` report in `_rsp_postexec`; do not change the test.

- [ ] **Step 5: Commit**

```bash
git add shell/rex-shell-progress.fish tests/test_session.py
git commit -m "feat: fish hooks"
```

---

### Task 5: README, licence, end-to-end check in Rex

**Files:**
- Create: `README.md`, `LICENSE`
- Modify: `tests/test_functions.py` (add `test_every_shell_is_tested`)

- [ ] **Step 1: Add `test_every_shell_is_tested`**: all three hook files exist, and every shell installed on this machine appears in `harness.shells()`. Run `python3 -m unittest discover -s tests -v`; expect all to pass.

- [ ] **Step 2: Write `LICENSE`**: MIT, with the same copyright holder as `~/Projects/bayoudhi/herdr-shell-progress/LICENSE`, year 2026.

- [ ] **Step 3: Write `README.md`.** Sections:
  1. What it does (the "tab you left" moment), and what you see in Rex: the tab-header spinner on unfocused tabs, the session-picker marker, the Dock badge, the hover-card message.
  2. Requirements: Rex ≥ 0.1.0-preview.15; zsh ≥ 5.0, bash ≥ 3.2, fish ≥ 3.1.
  3. Install: `git clone … ~/rex-shell-progress`, plus the one rc line for each shell (`source ~/rex-shell-progress/shell/rex-shell-progress.zsh` in `~/.zshrc`; `.bash` in `~/.bashrc`; `.fish` in `~/.config/fish/config.fish`). Then open a new tab and run `sleep 5`.
  4. Configuration: the four `RSP_*` variables with their defaults, and the default ignore list.
  5. Checking it: `rex block call -b <block> program_status`.
  6. Limits:
     - The focused tab shows no spinner.
     - On bash < 5 the clock has whole-second resolution.
     - Under bash-preexec, aliases reach the ignore list under the alias's own name.
     - Off inside tmux and Herdr panes.
     - Shells reached over plain `ssh` are not covered.
     - Programs that report their own status should be in the ignore list. Otherwise the hook replaces their final record with its own, and a fast one's record is cleared (a `clear` with no `id` removes every record on the tab).
     - Rex's own Program Activity settings (Settings > Notifications > Program Activity: system notifications, sounds, Dock badge, per state) apply to every slow command, because they are set per state, not per program. Turn Done off there, raise `RSP_THRESHOLD`, set `RSP_KEEP_SUCCESS=0`, or use Mute Tab, if that is too much.
  7. Running the tests.

- [ ] **Step 4: Check end to end in Rex** (needs a Rex terminal). For each of `/bin/zsh -f -i`, `bash --norc --noprofile -i`, `fish --no-config -i`:

```bash
B=$(rex window new -s "$REX_BLOCK" rsp-check --focus=false --json -- <shell> \
    | python3 -c 'import json,sys;print(json.load(sys.stdin)["block_ids"][0])')
rex send -b $B "source $PWD/shell/rex-shell-progress.<ext>"$'\n'
rex send -b $B $'sleep 4\n'; sleep 1.5; rex block call -b $B program_status
#   expect: state "working", app "sleep", owner name = the shell
sleep 4; rex block call -b $B program_status
#   expect: state "done", app "sleep", msg "ok · 4s"
rex send -b $B $'sleep 3; false\n'; sleep 4.5; rex block call -b $B program_status
#   expect: state "error", msg "exit 1 · 3s"
rex window close "$(rex block inspect $B --json | python3 -c 'import json,sys;print(json.load(sys.stdin)["window_id"])')"
```

  If `rex block inspect --json` has no `window_id` field, close the window using the id that `rex window new` printed. Record any mismatch as a bug and fix it before committing.

- [ ] **Step 5: Commit**

```bash
git add README.md LICENSE tests/test_functions.py
git commit -m "docs: README and licence"
```
