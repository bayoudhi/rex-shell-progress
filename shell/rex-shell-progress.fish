# rex-shell-progress for fish (3.1 and later).
#
# Reports each command to Rex with the Program Status Protocol (OSC 7501), so
# a slow command shows Rex's working spinner on a tab you have left, and leaves
# a done, error or idle marker when it ends. Source this file from
# ~/.config/fish/config.fish.
#
# Settings, read at each command:
#   RSP_THRESHOLD     seconds before a command counts as slow (default 2)
#   RSP_IGNORE        space-separated programs to ignore, replacing the defaults
#   RSP_IGNORE_EXTRA  space-separated programs to ignore, added to the defaults
#   RSP_KEEP_SUCCESS  0 clears a success at once instead of leaving "done"

# Only in a Rex terminal, and not inside tmux or a Herdr pane.
if test -n "$REX_BLOCK"; and test -z "$TMUX"; and test -z "$HERDR_PANE_ID"

    # Sourcing the file again keeps the hook state, so the command that
    # sourced it still gets its final report.
    set -g _rsp_reply ''
    set -q _rsp_shown; or set -g _rsp_shown 0
    set -q _rsp_start; or set -g _rsp_start ''
    set -q _rsp_cur_app; or set -g _rsp_cur_app ''

    set -g _rsp_default_ignore vim nvim vi less more man ssh mosh top htop btop \
        tmux zellij watch zsh bash sh fish claude codex opencode droid gemini pi

    # _rsp_program LINE: the program a command line runs, as a basename.
    # Skips NAME=value assignments, the wrappers command, builtin, exec, env,
    # nohup and time, and options right after a wrapper.
    function _rsp_program
        set -g _rsp_reply ''
        set -l after_wrapper 0
        for w in (string split -n ' ' -- (string replace -ra '\s' ' ' -- "$argv[1]"))
            set w (string replace -r '[;|&<>()].*' '' -- $w)
            set w (string replace -ra '["\']' '' -- $w)
            test -n "$w"; or return 0
            if string match -qr '^[A-Za-z_][A-Za-z0-9_]*=' -- $w
                continue
            end
            if contains -- $w command builtin exec env nohup time
                set after_wrapper 1
                continue
            end
            if test $after_wrapper = 1; and string match -q -- '-*' $w
                continue
            end
            set w (string replace -r '^\\\\' '' -- $w)
            set -g _rsp_reply (string replace -r '.*/' '' -- $w)
            return 0
        end
    end

    # _rsp_app NAME: NAME if Rex accepts it as an app id, else "shell".
    function _rsp_app
        if string match -qr '^[A-Za-z0-9_.+-]{1,32}$' -- "$argv[1]"
            set -g _rsp_reply $argv[1]
        else
            set -g _rsp_reply shell
        end
    end

    # _rsp_bytes TEXT: the length of valid UTF-8 TEXT in bytes, in
    # _rsp_reply. Counts the characters of 2, 3 and 4 bytes with builtins.
    function _rsp_bytes
        set -l a (string replace -ra '[\x00-\x7f]' '' -- "$argv[1]")
        set -l b (string replace -ra '[\x{80}-\x{7ff}]' '' -- "$a")
        set -l c (string replace -ra '[\x{800}-\x{ffff}]' '' -- "$b")
        set -g _rsp_reply (math (string length -- "$argv[1]") + (string length -- "$a") \
            + (string length -- "$b") + (string length -- "$c"))
    end

    # _rsp_text LINE: LINE as one line of text Rex accepts: control characters
    # become spaces, bytes that are not UTF-8 become "?", spaces collapse, and
    # the result is cut to 200 bytes on a character boundary, with "…" after
    # a cut.
    function _rsp_text
        set -l s "$argv[1]"
        # fish keeps each byte that is not UTF-8 as a character from U+F600
        # to U+F6FF. Without one, the line is valid UTF-8 and builtins do it.
        if not string match -qr '[\x{f600}-\x{f6ff}]' -- $s
            # Controls first: a newline would split the substitutions below.
            set s (string replace -ra '[\x00-\x1f\x7f-\x9f]' ' ' -- $s)
            set s (string sub -l 1024 -- $s)
            set s (string replace -ra '  +' ' ' -- $s)
            set s (string trim -c ' ' -- $s)
            _rsp_bytes "$s"
            if test $_rsp_reply -gt 200
                # The longest prefix of at most 200 bytes, by bisection.
                set -l lo 0
                set -l hi (string length -- "$s")
                test $hi -le 200; or set hi 200
                while test $lo -lt $hi
                    set -l mid (math "ceil(($lo + $hi) / 2)")
                    _rsp_bytes (string sub -l $mid -- $s)
                    if test $_rsp_reply -le 200
                        set lo $mid
                    else
                        set hi (math $mid - 1)
                    end
                end
                set s (string sub -l $lo -- $s)…
            end
            set -g _rsp_reply "$s"
            return 0
        end

        # Not UTF-8: work on the bytes. Each unit is one output character,
        # written as printf escapes, with its length in bytes.
        set -l b (string split -n ' ' -- (printf '%s' $s | od -An -v -tu1))
        set b $b[1..1024]
        set -l n (count $b)
        set -l units
        set -l lens
        set -l i 1
        while test $i -le $n
            set -l x $b[$i]
            if test $x -lt 32 -o $x -eq 127
                set -a units '\x20'; set -a lens 1
                set i (math $i + 1); continue
            else if test $x -lt 128
                set -a units (printf '\\\\x%02x' $x); set -a lens 1
                set i (math $i + 1); continue
            end
            set -l need 0
            set -l lo 128
            set -l hi 191
            if test $x -ge 194 -a $x -le 223
                set need 1
            else if test $x -eq 224
                set need 2; set lo 160
            else if test $x -eq 237
                set need 2; set hi 159
            else if test $x -ge 225 -a $x -le 239
                set need 2
            else if test $x -eq 240
                set need 3; set lo 144
            else if test $x -ge 241 -a $x -le 243
                set need 3
            else if test $x -eq 244
                set need 3; set hi 143
            end
            set -l ok 0
            if test $need -gt 0
                set ok 1
                set -l j $i
                set -l last (math $i + $need)
                while test $j -lt $last
                    set j (math $j + 1)
                    if test $j -gt $n; or test $b[$j] -lt $lo; or test $b[$j] -gt $hi
                        set ok 0
                        break
                    end
                    set lo 128
                    set hi 191
                end
            end
            if test $ok = 0
                set -a units '?'; set -a lens 1
                set i (math $i + 1); continue
            end
            set -l j (math $i + 1)
            if test $x -eq 194 -a $b[$j] -le 159
                set -a units '\x20'; set -a lens 1  # C1 control
            else
                set -l u (printf '\\\\x%02x' $b[$i..(math $i + $need)])
                set -a units (string join '' -- $u)
                set -a lens (math $need + 1)
            end
            set i (math $i + $need + 1)
        end

        # Collapse spaces, trim, and cut to 200 bytes.
        set -l out
        set -l total 0
        set -l cut 0
        set -l space 1
        set -l idx 0
        set -l nunits (count $units)
        while test $idx -lt $nunits
            set idx (math $idx + 1)
            if test "$units[$idx]" = '\x20'
                test $space = 1; and continue
                set space 1
            else
                set space 0
            end
            if test (math $total + $lens[$idx]) -gt 200
                set cut 1
                break
            end
            set -a out $units[$idx]
            set total (math $total + $lens[$idx])
        end
        # Trim a trailing space, unless a cut follows it (as in zsh and bash).
        if test $cut = 0; and set -q out[1]; and test "$out[-1]" = '\x20'
            set -e out[-1]
        end
        set -l text ''
        if set -q out[1]
            set text (printf (string join '' -- $out))
        end
        if test $cut = 1
            set text "$text…"
        end
        set -g _rsp_reply "$text"
    end

    # _rsp_b64 TEXT: standard base64 of TEXT's bytes, with padding.
    function _rsp_b64
        set -g _rsp_reply (printf '%s' "$argv[1]" | base64 | string join '')
    end

    # _rsp_elapsed MS: "4s", "1m05s" or "2h03m".
    function _rsp_elapsed
        set -l s (math "floor($argv[1] / 1000)")
        if test $s -lt 60
            set -g _rsp_reply {$s}s
        else if test $s -lt 3600
            set -g _rsp_reply (printf '%dm%02ds' (math "floor($s / 60)") (math "$s % 60"))
        else
            set -g _rsp_reply (printf '%dh%02dm' (math "floor($s / 3600)") (math "floor($s % 3600 / 60)"))
        end
    end

    # _rsp_threshold_ms: RSP_THRESHOLD in whole milliseconds (default 2000).
    function _rsp_threshold_ms
        set -l v "$RSP_THRESHOLD"
        if not string match -qr '^([0-9]+\.?[0-9]*|\.[0-9]+)$' -- $v
            set -g _rsp_reply 2000
            return 0
        end
        set -l parts (string split -m 1 . -- $v)
        set -l int $parts[1]
        test -n "$int"; or set int 0
        set -l frac (string sub -l 3 -- "$parts[2]"000)
        set -g _rsp_reply (math "$int * 1000 + $frac")
    end

    # _rsp_signame CODE: the name of the signal behind exit code CODE (> 128).
    function _rsp_signame
        set -l n (math $argv[1] - 128)
        set -l name ''
        if test $n -ge 1 -a $n -lt 128
            set name (command kill -l $n 2>/dev/null)
        end
        set name (string replace -r '^SIG' '' -- "$name")
        if string match -qr '^[A-Z0-9+-]+$' -- "$name"
            set -g _rsp_reply SIG$name
        else
            set -g _rsp_reply "signal $n"
        end
    end

    # _rsp_ignored NAME: status 0 when NAME is on the ignore list.
    function _rsp_ignored
        test -n "$argv[1]"; or return 1
        set -l list $_rsp_default_ignore
        if test -n "$RSP_IGNORE"
            set list (string split -n ' ' -- (string replace -ra '\s' ' ' -- "$RSP_IGNORE"))
        end
        set -a list (string split -n ' ' -- (string replace -ra '\s' ' ' -- "$RSP_IGNORE_EXTRA"))
        contains -- $argv[1] $list
    end

    function _rsp_emit
        printf '\e]7501;%s\e\\' $argv[1]
    end

    # _rsp_report_working LINE APP
    function _rsp_report_working
        _rsp_text $argv[1]
        _rsp_b64 "$_rsp_reply"
        _rsp_emit "state=working:app=$argv[2]:msg=$_rsp_reply"
    end

    function _rsp_report_clear
        _rsp_emit state=clear
        set -g _rsp_shown 0
    end

    # _rsp_report_final CODE MS APP: the result of a finished command.
    function _rsp_report_final
        set -l code $argv[1]
        set -l ms $argv[2]
        set -l app $argv[3]
        set -l dot ·
        _rsp_threshold_ms
        if test $ms -lt $_rsp_reply
            _rsp_report_clear
            return 0
        end
        _rsp_elapsed $ms
        set -l e $_rsp_reply
        set -l state
        set -l msg
        if test $code -eq 0
            if test "$RSP_KEEP_SUCCESS" = 0
                _rsp_report_clear
                return 0
            end
            set state done
            set msg "ok $dot $e"
        else if test $code -le 128
            set state error
            set msg "exit $code $dot $e"
        else
            _rsp_signame $code
            set state idle
            set msg "$_rsp_reply $dot $e"
        end
        _rsp_b64 "$msg"
        _rsp_emit "state=$state:app=$app:msg=$_rsp_reply"
        set -g _rsp_shown 1
    end

    # Hooks only in interactive shells. Defining them again replaces them, so
    # sourcing twice still installs them once.
    if status is-interactive
        set -g _rsp_loaded 1

        function _rsp_preexec --on-event fish_preexec
            _rsp_program $argv[1]
            set -g _rsp_start ''
            # Leaving a shell: nothing would replace a working report.
            contains -- "$_rsp_reply" exit logout; and return 0
            if _rsp_ignored "$_rsp_reply"
                test "$_rsp_shown" = 1; and _rsp_report_clear
                return 0
            end
            _rsp_app "$_rsp_reply"
            set -g _rsp_cur_app $_rsp_reply
            # A leading space keeps a line out of history: send only the
            # program.
            if string match -qr '^\s' -- $argv[1]
                _rsp_report_working $_rsp_cur_app $_rsp_cur_app
            else
                _rsp_report_working $argv[1] $_rsp_cur_app
            end
            set -g _rsp_start 1
        end

        function _rsp_postexec --on-event fish_postexec
            set -l code $status
            test -n "$_rsp_start"; or return 0
            set -g _rsp_start ''
            _rsp_report_final $code $CMD_DURATION $_rsp_cur_app
        end
    end
end
