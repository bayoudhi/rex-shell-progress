# rex-shell-progress for zsh.
#
# Reports each command to Rex with the Program Status Protocol (OSC 7501), so
# a slow command shows Rex's working spinner on a tab you have left, and leaves
# a done, error or idle marker when it ends. Source this file from ~/.zshrc.
#
# Settings, read at each command:
#   RSP_THRESHOLD     seconds before a command counts as slow (default 2)
#   RSP_IGNORE        space-separated programs to ignore, replacing the defaults
#   RSP_IGNORE_EXTRA  space-separated programs to ignore, added to the defaults
#   RSP_KEEP_SUCCESS  0 clears a success at once instead of leaving "done"

# Only in a Rex terminal, and not inside tmux or a Herdr pane.
[[ -n ${REX_BLOCK-} && -z ${TMUX-} && -z ${HERDR_PANE_ID-} ]] || return 0

# Sourcing the file again (say, `source ~/.zshrc`) keeps the hook state, so
# the command that sourced it still gets its final report.
typeset -g _rsp_reply=
typeset -g _rsp_shown=${_rsp_shown:-0}
typeset -g _rsp_start=${_rsp_start-}
typeset -g _rsp_cur_app=${_rsp_cur_app-}

typeset -ga _rsp_default_ignore
_rsp_default_ignore=(
  vim nvim vi less more man ssh mosh top htop btop tmux zellij watch
  zsh bash sh fish
  claude codex opencode droid gemini pi
)

# _rsp_program LINE: the program a command line runs, as a basename.
# Skips NAME=value assignments, the wrappers command, builtin, exec, env,
# nohup and time, and options right after a wrapper.
_rsp_program() {
  emulate -L zsh
  setopt localoptions extendedglob
  local w after_wrapper=0
  _rsp_reply=
  for w in ${(Q)${(z)1}}; do
    if [[ $w == [A-Za-z_][A-Za-z0-9_]#=* ]]; then
      continue
    fi
    case $w in
      (command|builtin|exec|env|nohup|time)
        after_wrapper=1
        continue
        ;;
    esac
    if (( after_wrapper )) && [[ $w == -* ]]; then
      continue
    fi
    w=${w#\\}
    _rsp_reply=${w##*/}
    return 0
  done
}

# _rsp_app NAME: NAME if Rex accepts it as an app id, else "shell".
_rsp_app() {
  emulate -L zsh
  setopt localoptions extendedglob nomultibyte
  if [[ $1 == [A-Za-z0-9_.+-](#c1,32) ]]; then
    _rsp_reply=$1
  else
    _rsp_reply=shell
  fi
}

# _rsp_text LINE: LINE as one line of text Rex accepts: control characters
# become spaces, bytes that are not UTF-8 become "?", spaces collapse, and the
# result is cut to 200 bytes on a character boundary, with "…" after a cut.
_rsp_text() {
  emulate -L zsh
  setopt localoptions extendedglob nomultibyte
  local s=${1[1,1024]} out c
  local -i i n b need lo hi k
  if [[ $s != *[$'\x80'-$'\xff']* ]]; then
    # Printable ASCII and C0 controls only: no per-byte work.
    out=${s//[$'\x00'-$'\x1f'$'\x7f']/ }
  else
    n=${#s}
    i=1
    while (( i <= n )); do
      c=${s[i]}
      b=$(( #c ))
      if (( b < 0x20 || b == 0x7f )); then
        out+=' '; (( i++ )); continue
      elif (( b < 0x80 )); then
        out+=$c; (( i++ )); continue
      fi
      # Lead byte: how many continuation bytes, and the range of the first.
      lo=0x80 hi=0xbf
      if (( b >= 0xc2 && b <= 0xdf )); then need=1
      elif (( b == 0xe0 )); then need=2 lo=0xa0
      elif (( b == 0xed )); then need=2 hi=0x9f
      elif (( b >= 0xe1 && b <= 0xef )); then need=2
      elif (( b == 0xf0 )); then need=3 lo=0x90
      elif (( b >= 0xf1 && b <= 0xf3 )); then need=3
      elif (( b == 0xf4 )); then need=3 hi=0x8f
      else out+='?'; (( i++ )); continue
      fi
      for (( k = 1; k <= need; k++ )); do
        c=${s[i+k]}
        [[ -n $c ]] || break
        b=$(( #c ))
        (( b >= lo && b <= hi )) || break
        lo=0x80 hi=0xbf
      done
      if (( k <= need )); then
        out+='?'; (( i++ )); continue
      fi
      c=${s[i,i+need]}
      if [[ $c == $'\xc2'[$'\x80'-$'\x9f'] ]]; then
        out+=' '  # C1 control
      else
        out+=$c
      fi
      (( i += need + 1 ))
    done
  fi
  out=${out//  ##/ }
  out=${out# }
  out=${out% }
  if (( ${#out} > 200 )); then
    c=${out[201]}
    out=${out[1,200]}
    if [[ $c == [$'\x80'-$'\xbf'] ]]; then
      # The cut split a character: drop its first bytes too.
      out=${out%%[$'\x80'-$'\xbf']#}
      out=${out[1,-2]}
    fi
    out+=$'\xe2\x80\xa6'
  fi
  _rsp_reply=$out
}

# _rsp_b64 TEXT: standard base64 of TEXT's bytes, with padding.
_rsp_b64() {
  emulate -L zsh
  setopt localoptions nomultibyte
  local s=$1 out= c
  local t='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  local -i i n=${#1} v x
  for (( i = 1; i <= n; i += 3 )); do
    c=${s[i]}; (( v = #c << 16 ))
    if (( i + 1 <= n )); then c=${s[i+1]}; (( x = #c, v |= x << 8 )); fi
    if (( i + 2 <= n )); then c=${s[i+2]}; (( x = #c, v |= x )); fi
    out+=${t[(v >> 18) + 1]}${t[((v >> 12) & 63) + 1]}
    if (( i + 1 <= n )); then out+=${t[((v >> 6) & 63) + 1]}; else out+='='; fi
    if (( i + 2 <= n )); then out+=${t[(v & 63) + 1]}; else out+='='; fi
  done
  _rsp_reply=$out
}

# _rsp_elapsed MS: "4s", "1m05s" or "2h03m".
_rsp_elapsed() {
  emulate -L zsh
  local -i s=$(( $1 / 1000 ))
  if (( s < 60 )); then
    _rsp_reply="${s}s"
  elif (( s < 3600 )); then
    _rsp_reply="$(( s / 60 ))m${(l:2::0:)$(( s % 60 ))}s"
  else
    _rsp_reply="$(( s / 3600 ))h${(l:2::0:)$(( s % 3600 / 60 ))}m"
  fi
}

# _rsp_threshold_ms: RSP_THRESHOLD in whole milliseconds (default 2000).
_rsp_threshold_ms() {
  emulate -L zsh
  setopt localoptions extendedglob
  local v=${RSP_THRESHOLD-} int frac=
  if [[ $v != ([0-9]##(.[0-9]#|)|.[0-9]##) ]]; then
    _rsp_reply=2000
    return
  fi
  int=${v%%.*}
  [[ $v == *.* ]] && frac=${v#*.}
  int=${int##0##}
  frac=${(r:3::0:)${frac[1,3]}}
  frac=${frac##0##}
  _rsp_reply=$(( ${int:-0} * 1000 + ${frac:-0} ))
}

# _rsp_signame CODE: the name of the signal behind exit code CODE (> 128).
_rsp_signame() {
  emulate -L zsh
  local -i n=$(( $1 - 128 ))
  local name=
  (( n >= 1 && n + 1 <= ${#signals} )) && name=${signals[n + 1]}
  if [[ -n $name && $name != (ZERR|DEBUG|EXIT) ]]; then
    _rsp_reply=SIG$name
  else
    _rsp_reply="signal $n"
  fi
}

# _rsp_ignored NAME: status 0 when NAME is on the ignore list.
_rsp_ignored() {
  emulate -L zsh
  [[ -n $1 ]] || return 1
  local -a list
  if [[ -n ${RSP_IGNORE-} ]]; then
    list=(${=RSP_IGNORE})
  else
    list=($_rsp_default_ignore)
  fi
  list+=(${=RSP_IGNORE_EXTRA-})
  (( ${list[(Ie)$1]} ))
}

_rsp_emit() {
  print -rn -- $'\e]7501;'"$1"$'\e\\'
}

# _rsp_report_working LINE APP
_rsp_report_working() {
  emulate -L zsh
  _rsp_text "$1"
  _rsp_b64 "$_rsp_reply"
  _rsp_emit "state=working:app=${2}:msg=${_rsp_reply}"
}

_rsp_report_clear() {
  emulate -L zsh
  _rsp_emit "state=clear"
  _rsp_shown=0
}

# _rsp_report_final CODE MS APP: the result of a finished command.
_rsp_report_final() {
  emulate -L zsh
  local -i code=$1 ms=$2
  local app=$3 state msg dot=$'\xc2\xb7'
  _rsp_threshold_ms
  if (( ms < _rsp_reply )); then
    _rsp_report_clear
    return
  fi
  _rsp_elapsed $ms
  local e=$_rsp_reply
  if (( code == 0 )); then
    if [[ ${RSP_KEEP_SUCCESS-} == 0 ]]; then
      _rsp_report_clear
      return
    fi
    state=done msg="ok $dot $e"
  elif (( code <= 128 )); then
    state=error msg="exit $code $dot $e"
  else
    _rsp_signame $code
    state=idle msg="$_rsp_reply $dot $e"
  fi
  _rsp_b64 "$msg"
  _rsp_emit "state=${state}:app=${app}:msg=${_rsp_reply}"
  _rsp_shown=1
}

# _rsp_now_ms: the wall clock in whole milliseconds.
_rsp_now_ms() {
  emulate -L zsh
  _rsp_reply=$(( epochtime[1] * 1000 + epochtime[2] / 1000000 ))
}

# Before each command. $1 is the line as typed, $2 the line with aliases
# expanded.
_rsp_preexec() {
  emulate -L zsh
  _rsp_program "${2:-$1}"
  _rsp_start=
  # Leaving a shell: nothing would replace a working report.
  [[ $_rsp_reply == (exit|logout) ]] && return 0
  if _rsp_ignored "$_rsp_reply"; then
    (( _rsp_shown )) && _rsp_report_clear
    return 0
  fi
  _rsp_app "$_rsp_reply"
  _rsp_cur_app=$_rsp_reply
  # A leading space keeps a line out of history: send only the program.
  if [[ $1 == [[:space:]]* ]]; then
    _rsp_report_working "$_rsp_cur_app" "$_rsp_cur_app"
  else
    _rsp_report_working "$1" "$_rsp_cur_app"
  fi
  _rsp_now_ms
  _rsp_start=$_rsp_reply
}

# Before each prompt.
_rsp_precmd() {
  local code=$?
  emulate -L zsh
  [[ -n $_rsp_start ]] || return 0
  _rsp_now_ms
  local -i ms=$(( _rsp_reply - _rsp_start ))
  _rsp_start=
  _rsp_report_final $code $ms "$_rsp_cur_app"
}

zmodload zsh/datetime 2>/dev/null

# Hooks only in interactive shells, and only once.
[[ -o interactive ]] || return 0
(( ${+_rsp_loaded} )) && return 0
typeset -g _rsp_loaded=1
autoload -Uz add-zsh-hook
add-zsh-hook preexec _rsp_preexec
add-zsh-hook precmd _rsp_precmd
