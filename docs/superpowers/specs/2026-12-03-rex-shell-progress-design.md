# rex-shell-progress — design

Date: 2026-12-03. Status: approved 2026-12-03; checked against the Rex docs
on 2026-12-04.

Items marked **[call]** are Claude's proposals, not decisions the user made.
Correct any of them before planning.

## Why

Rex shows a program's activity — a spinner on the header of a tab you are not
looking at, a marker in the session picker, a Dock badge, the message in the
tab's hover card — only when the program reports it with the Program Status
Protocol (OSC 7501). Since Rex 0.1.0-preview.15 it no longer guesses from screen
output. Plain shell commands never report, so `cargo build` or `sleep 30` in a
tab you have left looks idle.

The user wants to start a slow command, switch to another tab, and see that it
is still running; then come back to a marker that says how it ended.

This is a standalone tool for Rex, in its own repo. It is not part of
herdr-shell-progress and shares no code with it.

## Goals

- A slow shell command puts Rex's working spinner on its tab while it runs.
- When it ends, the tab keeps a result — done (exit 0), error (non-zero exit),
  or idle (killed by a signal, such as Ctrl+C) — with a short message such as
  `ok · 4m12s`.
- Fast commands leave nothing behind.
- Install is: clone, then source one file from the shell's rc file. No build
  step, no compiled binary, no background process.
- zsh, bash and fish. **[call]**

## Non-goals

- A live elapsed timer. Rex shows the state, not a ticking label, and
  reporting more than once per command would mean writing into the terminal
  while the command owns it.
- Anything on the focused tab. Rex does not draw the spinner there.
- Herdr, tmux or other multiplexers running inside a Rex tab: the hook stays
  off inside them.
- Shells on machines reached with plain `ssh` from a Rex tab. Shells that run
  on a Rex server do work, since Rex sets `REX_BLOCK` there.
- Notifications of its own. Rex's Program Activity settings (Settings >
  Notifications > Program Activity) already give a Dock badge, macOS
  notifications and sounds. They are set per state, not per program, so
  whatever the user has on for Done and Error will fire for every slow
  command too. The README says how to turn that down.

## Anti-goals

Any of these makes it a failure even if the spinner works:

- Garbled program output. Only the shell writes reports, only from its own
  hooks, and only while no command is running.
- A noticeably slower prompt.
- Taking over a tab whose program reports its own status (Claude Code, Codex,
  …). Those, and long-lived interactive programs, are ignored.
- Breaking the user's existing prompt and hooks: oh-my-zsh, starship, atuin,
  and the herdr-shell-progress hook, which stays in the same rc file.

## Approaches considered

1. **Shell hooks only — picked by the user.** Before a command, the hook
   reports `working`; when the prompt returns, it reports the result or
   clears. Nothing to build, and nothing writes to the terminal from the
   background.
2. **Shell hooks plus a background timer**, as herdr-shell-progress does. It
   sends nothing for fast commands, but the timer writes into the terminal
   while the command may be printing, which risks garbled output and needs
   lock files to keep reports in order. It gains nothing visible in Rex,
   because the focused tab never shows the spinner.
3. **A Rex Lua script, no shell hooks.** Ruled out: Rex exposes no
   per-command exit code (`terminal.child_exited` fires only when the shell
   itself exits), and Lua cannot create status records.

## Verified on Rex 0.1.0-preview.25

A throwaway zsh hook, checked with `rex block call -b BLOCK program_status`:

- A report printed from `preexec` is owned by the shell (`owner=zsh`). It
  lasted through commands that spawn short-lived children (`sh -c 'sleep 0.3;
  …'`, loops, `echo; sleep`) in 5 of 5 runs. The Discord report of reports
  being credited to a short-lived child did not happen here.
- `done` and `error` survive the next prompt with the user's real setup
  (oh-my-zsh, starship, atuin). The next report replaces them.
- `state=clear` removes the record.
- A hook appended to `precmd_functions` after starship's and atuin's still
  reads the right `$?`.
- The user saw the spinner on the unfocused tab's header.
- Each report replaces the record whole, so the final report must send `app`
  again or the tab loses the program's icon.

Re-checked on 2026-12-04, against the protocol page (revision 0.4, unchanged
since 2026-10-10) and the changelogs up to server 1.0.1 and Mac
1.0.0-preview.3, which change nothing about reports. Tested on the running
server, still 0.1.0-preview.25:

- Rex discards a report whole when the decoded `msg` holds a C0 control (a
  tab), a C1 control (U+0085 alone, validly encoded) or a byte that is not
  UTF-8 (a Latin-1 `é`). The previous record stays.
- `idle` after Ctrl+C survives the user's real prompt and an empty Enter. The
  protocol lets a terminal drop `idle` at an OSC 133 prompt mark; Rex did not.
- A `clear` with no `id` removes every record on the terminal, child records
  of other programs included (protocol, States).

## Behaviour

**Activation.** Only when `REX_BLOCK` is set, and not inside tmux (`TMUX`) or
a Herdr pane (`HERDR_PANE_ID`). Otherwise sourcing the file does nothing.
**[call]**

**Before each command** (zsh `preexec`; bash through bash-preexec or a `DEBUG`
trap; fish `fish_preexec`):

- Find the program name: the first word of the command line — after alias
  expansion where the shell provides it — skipping leading `VAR=value`
  assignments and the wrappers `command`, `builtin`, `exec`, `env`, `nohup`,
  `time`. Take its basename.
- If the program is on the ignore list, report nothing now or at the end.
- If the program is `exit` or `logout`, report nothing: the shell is going
  away and nothing would replace a working report. (Added after the final
  review.)
- Otherwise print
  `ESC ] 7501 ; state=working:app=<program>:msg=<base64 command line> ESC \`.
  The command line is collapsed to one line and cut to a safe length.
  Control characters (C0, DEL and C1) become spaces and bytes that are not
  valid UTF-8 become `?`, because Rex discards a report that has either. A
  program name outside `[A-Za-z0-9_.+-]{1,32}` is sent as `shell`.
  A command line that starts with a space, the usual way to keep a line out
  of history, sends only the program name as its message. (Added after the
  final review.)
- Record the start time.

**After each command** (zsh `precmd`; bash `PROMPT_COMMAND`; fish
`fish_postexec`). Capture the exit code first.

| Case | Report | Message |
|---|---|---|
| nothing tracked | none | |
| ran under the threshold | `state=clear` | |
| exit 0 | `done` | `ok · 4s` |
| exit 1–128 | `error` | `exit 1 · 12s` |
| exit above 128 | `idle` | `SIGINT · 3s` (the signal's name) |

Every final report repeats `app`. A result stays until the next command's
report (`working` or `clear`) replaces it. Rex may also stop showing a `done`
marker on its own once the user looks at the tab.

Elapsed is formatted `4s`, `1m05s`, `2h03m`. **[call]**

All reports use the root record (no `id`), which is what the spike verified.

## Configuration **[call]**

Environment variables, read at each command, so a change applies without
restarting the shell:

- `RSP_THRESHOLD`: seconds before a command counts as slow. Default `2`,
  matching herdr-shell-progress.
- `RSP_IGNORE_EXTRA`: space-separated program names, added to the defaults.
- `RSP_IGNORE`: replaces the default list.
- `RSP_KEEP_SUCCESS=0`: clear a success at once instead of leaving `done`.
  Failures always stay.

Default ignore list: `vim nvim vi less more man ssh mosh top htop btop tmux
zellij watch`, the shells `zsh bash sh fish`, and the agents `claude codex
opencode droid gemini pi`.

A program that reports its own status but is not on the list loses its final
record: the hook replaces it with its own, or clears it if the program was
fast. The shell cannot read records back, so the fix is to add the program to
`RSP_IGNORE_EXTRA`; the README says so.

## Repo **[call]**

`~/Projects/bayoudhi/rex-shell-progress`, its own git repo, MIT licence.

- `shell/rex-shell-progress.zsh`, `.bash`, `.fish`
- `README.md`: what it does, install lines for each shell, configuration, and
  how to check it with `rex block call program_status`.
- `tests/`: run each shell through its hooks and check the escape sequences it
  prints. The tests do not need Rex.

Publishing to GitHub is a later decision for the user.

## Left to the builder

- How each shell produces base64: a builtin where the shell has one, or one
  `base64` process per command. Measure the prompt cost either way.
- bash: use bash-preexec when it is loaded, otherwise a `DEBUG` trap, and
  never install a second `DEBUG` trap over someone else's — the same rules as
  herdr-shell-progress's `shell/init.bash`. (Built: the hooks install at the
  first prompt, since bash hides an existing `DEBUG` trap inside a sourced
  file, and the user's `$_`, `$?` and `PROMPT_COMMAND` stay as they were.)
- The test harness.
- Exact cut lengths, within the protocol's limits (`msg` at most 2048 bytes
  decoded, `app` at most 32 characters).
- Ctrl+Z reports `idle` with the stop signal's name. Acceptable as is.
