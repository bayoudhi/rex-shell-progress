# rex-shell-progress

Rex shows what a program is doing on its tab, but only when the program
reports it with the [Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status)
(OSC 7501). A plain shell command never does, so `cargo build` or `sleep 30`
in a tab you have left looks idle.

This adds the reports from your shell. Start a slow command, switch to another
tab, and the tab you left shows Rex's working indicator. When the command
ends, the tab keeps a marker that says how it went:

| The command | The tab shows | Message |
|---|---|---|
| exits 0 | done | `ok · 4m12s` |
| exits 1–128 | error | `exit 1 · 12s` |
| is killed by a signal, such as Ctrl+C | idle | `SIGINT · 3s` |
| takes less than 2 seconds | nothing | |

![demo](demo/app.gif)

*`ls` leaves no trace. `sleep 6` puts Rex's working dots on the `build` tab,
and they keep going while you work in `notes`. When it ends, the tab keeps
its done marker, the blue dot on its icon. Recorded with
[`demo/app.sh`](demo/app.sh).*

The marker stays until your next command. Rex shows the state the way it does
for any program that reports one:

- the working indicator on the command's tab,
- a marker in the session picker for sessions with a finished command,
- the message in the tab's hover card and in Activity,
- the Dock badge, which counts tabs with something you haven't seen.

It is plain shell code, one file per shell: no build step, no binary, and
nothing running in the background. Each report is printed by the shell itself
from its own hooks, before the command starts and before the next prompt, so
it never lands in the middle of a command's output.

## Requirements

- Rex 0.1.0-preview.15 or later.
- zsh 5.0 or later, bash 3.2 or later, or fish 3.1 or later. Tested with zsh
  5.9, bash 3.2.57 and 5.2, and fish 3.7 and 4.8.

## Install

Clone this repository, for example to `~/rex-shell-progress`:

```sh
git clone https://github.com/bayoudhi/rex-shell-progress ~/rex-shell-progress
```

and source the file for your shell from its rc file:

```sh
# ~/.zshrc
source ~/rex-shell-progress/shell/rex-shell-progress.zsh

# ~/.bashrc (best at the end)
source ~/rex-shell-progress/shell/rex-shell-progress.bash

# ~/.config/fish/config.fish
source ~/rex-shell-progress/shell/rex-shell-progress.fish
```

Then open a new tab, run `sleep 5`, and switch to another tab while it runs.

The file does nothing outside Rex (no `REX_BLOCK`), inside tmux, or inside a
Herdr pane, so the same rc file works everywhere.

To update, run `git -C ~/rex-shell-progress pull` and open a new tab.

Something wrong in your setup? [Open an issue](https://github.com/bayoudhi/rex-shell-progress/issues)
with your shell and its version, your prompt or plugin manager (oh-my-zsh,
starship, atuin, …), and what `rex block call -b <block> program_status`
shows (see [Checking it](#checking-it)).

## Configuration

Environment variables, read at each command, so a change takes effect without
restarting the shell:

| Variable | Default | Meaning |
|---|---|---|
| `RSP_THRESHOLD` | `2` | Seconds before a command counts as slow. Decimals work (`0.5`). |
| `RSP_IGNORE_EXTRA` | | Space-separated programs to ignore, added to the defaults. |
| `RSP_IGNORE` | the defaults | Space-separated programs to ignore, replacing the defaults. |
| `RSP_KEEP_SUCCESS` | `1` | `0` clears a success at once instead of leaving done. Failures always stay. |

An ignored program reports nothing, and clears the previous command's marker.
The defaults are programs that run for as long as you use them, shells, and
coding agents that report their own status:

```
vim nvim vi less more man ssh mosh top htop btop tmux zellij watch
zsh bash sh fish
claude codex opencode droid gemini pi
```

The program is the first word of the command, after `NAME=value`
assignments and the wrappers `command`, `builtin`, `exec`, `env`, `nohup` and
`time`. In zsh and in bash without bash-preexec, aliases are expanded first.

A command line that starts with a space, the usual way to keep it out of
history, sends only the program's name, not the line.

```sh
export RSP_THRESHOLD=5             # zsh, bash
export RSP_IGNORE_EXTRA="npm yarn"
set -gx RSP_THRESHOLD 5            # fish
```

## Checking it

Run `echo $REX_BLOCK` in the tab, start a slow command there, and from
another tab:

```sh
rex block call -b <block> program_status
```

While the command runs, the record says `"state":"working"` with the program
as `app`, and the shell as `owner`. Afterwards it holds the final state and
message.

## Limits

- There is no live timer: the shell reports when a command starts and when it
  ends, and never writes to the terminal while the command owns it.
- bash 3.2 and 4 have no sub-second clock, so there the threshold is accurate
  to about a second.
- In bash, the hooks install at the first prompt. With bash-preexec loaded
  (atuin, for example) they use it, and aliases reach the ignore list under
  the alias's own name. Without it they use a `DEBUG` trap, and stay off if
  something else already set one. A `PROMPT_COMMAND` entry added after this
  file that is more than one simple command (such as `[[ … ]] && …`) is
  taken for the first command of the session; sourcing the file at the end
  of `~/.bashrc` avoids that.
- In bash, the message is read from `history 1`; a command your history
  leaves out (for example with `HISTCONTROL=ignorespace`) shows the previous
  history line.
- fish runs `base64` once per report, and `od` for a line with bytes that
  are not UTF-8, which costs a few milliseconds per command.
- Off inside tmux and Herdr panes. Shells reached with plain `ssh` from a Rex
  tab are not covered; shells on a Rex server are, since Rex sets `REX_BLOCK`
  there.
- Programs that report their own status should be on the ignore list.
  Otherwise the hook replaces their final record with its own, and clears the
  record of one that ran under the threshold (a clear with no `id` removes
  every record on the tab).
- Rex's own Program Activity settings (Settings > Notifications > Program
  Activity: notifications, sounds and the Dock badge) apply to every slow
  command, because they are set per state, not per program. If that is too
  much, turn Done off there, raise `RSP_THRESHOLD`, set `RSP_KEEP_SUCCESS=0`,
  or use Mute Tab.

## Running the tests

```sh
python3 -m unittest discover -s tests -v
```

The tests need Python 3.8 or later and run every installed shell of the three;
a shell that is missing is skipped. They drive real interactive shells on a
pseudo-terminal and read the reports they print, so they do not need Rex.

## Licence

MIT. See [LICENSE](LICENSE).
