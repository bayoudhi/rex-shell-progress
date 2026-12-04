# rex-shell-progress for bash (3.2 and later).
#
# Reports each command to Rex with the Program Status Protocol (OSC 7501), so
# a slow command shows Rex's working spinner on a tab you have left, and leaves
# a done, error or idle marker when it ends. Source this file from ~/.bashrc,
# after anything that loads bash-preexec (such as atuin).
#
# Settings, read at each command:
#   RSP_THRESHOLD     seconds before a command counts as slow (default 2)
#   RSP_IGNORE        space-separated programs to ignore, replacing the defaults
#   RSP_IGNORE_EXTRA  space-separated programs to ignore, added to the defaults
#   RSP_KEEP_SUCCESS  0 clears a success at once instead of leaving "done"

# Only in a Rex terminal, and not inside tmux or a Herdr pane.
[[ -n ${REX_BLOCK-} && -z ${TMUX-} && -z ${HERDR_PANE_ID-} ]] || return 0

# Sourcing the file again keeps the hook state, so the command that sourced it
# still gets its final report.
_rsp_reply=
_rsp_shown=${_rsp_shown:-0}
_rsp_start=${_rsp_start-}
_rsp_cur_app=${_rsp_cur_app-}
_rsp_status=${_rsp_status:-0}
_rsp_armed=${_rsp_armed:-0}  # the first prompt arms the DEBUG trap

_rsp_default_ignore='vim nvim vi less more man ssh mosh top htop btop tmux zellij watch
zsh bash sh fish
claude codex opencode droid gemini pi'

# Spelled out, because bash ranges such as [a-z] follow the locale.
_rsp_word_chars='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_'
_rsp_digits='0123456789'

# _rsp_program LINE: the program a command line runs, as a basename.
# Skips NAME=value assignments, the wrappers command, builtin, exec, env,
# nohup and time, and options right after a wrapper.
_rsp_program() {
  local rest=$1 w after_wrapper=0
  _rsp_reply=
  while :; do
    rest=${rest#"${rest%%[![:space:]]*}"}
    [[ -n $rest ]] || return 0
    w=${rest%%[[:space:]]*}
    rest=${rest#"$w"}
    w=${w%%[;|&<>\(\)]*}
    w=${w//[\"\']/}
    [[ -n $w ]] || return 0
    if [[ $w == [${_rsp_word_chars}]*=* && ${w%%=*} != *[!${_rsp_word_chars}]* \
          && ${w:0:1} != [${_rsp_digits}] ]]; then
      continue
    fi
    case $w in
      command|builtin|exec|env|nohup|time)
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
  local LC_ALL=C
  if [[ -n $1 && ${#1} -le 32 && $1 != *[!${_rsp_word_chars}.+-]* ]]; then
    _rsp_reply=$1
  else
    _rsp_reply=shell
  fi
}

# _rsp_byte CHAR: the byte value of CHAR, 0 to 255 (callers set LC_ALL=C).
_rsp_byte() {
  printf -v _rsp_reply '%d' "'$1"
  (( _rsp_reply < 0 )) && (( _rsp_reply += 256 ))
  return 0
}

# _rsp_text LINE: LINE as one line of text Rex accepts: control characters
# become spaces, bytes that are not UTF-8 become "?", spaces collapse, and the
# result is cut to 200 bytes on a character boundary, with "…" after a cut.
_rsp_text() {
  local LC_ALL=C
  local s=${1:0:1024} out= c
  local i n b need lo hi k
  if [[ $s != *[$'\x80'-$'\xff']* ]]; then
    # Printable ASCII and C0 controls only: no per-byte work.
    out=${s//[$'\x01'-$'\x1f'$'\x7f']/ }
  else
    n=${#s}
    i=0
    while (( i < n )); do
      c=${s:i:1}
      _rsp_byte "$c"; b=$_rsp_reply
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
        (( i + k < n )) || break
        _rsp_byte "${s:i+k:1}"
        (( _rsp_reply >= lo && _rsp_reply <= hi )) || break
        lo=0x80 hi=0xbf
      done
      if (( k <= need )); then
        out+='?'; (( i++ )); continue
      fi
      c=${s:i:need+1}
      if [[ $c == $'\xc2'[$'\x80'-$'\x9f'] ]]; then
        out+=' '  # C1 control
      else
        out+=$c
      fi
      (( i += need + 1 ))
    done
  fi
  while [[ $out == *'  '* ]]; do
    out=${out//  / }
  done
  out=${out# }
  out=${out% }
  if (( ${#out} > 200 )); then
    c=${out:200:1}
    out=${out:0:200}
    if [[ $c == [$'\x80'-$'\xbf'] ]]; then
      # The cut split a character: drop its first bytes too.
      while [[ $out == *[$'\x80'-$'\xbf'] ]]; do
        out=${out%?}
      done
      out=${out%?}
    fi
    out+=$'\xe2\x80\xa6'
  fi
  _rsp_reply=$out
}

# _rsp_b64 TEXT: standard base64 of TEXT's bytes, with padding.
_rsp_b64() {
  local LC_ALL=C
  local s=$1 out=
  local t='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  local i n=${#1} v
  for (( i = 0; i < n; i += 3 )); do
    _rsp_byte "${s:i:1}"; v=$(( _rsp_reply << 16 ))
    if (( i + 1 < n )); then _rsp_byte "${s:i+1:1}"; (( v |= _rsp_reply << 8 )); fi
    if (( i + 2 < n )); then _rsp_byte "${s:i+2:1}"; (( v |= _rsp_reply )); fi
    out+=${t:v>>18:1}${t:(v>>12)&63:1}
    if (( i + 1 < n )); then out+=${t:(v>>6)&63:1}; else out+='='; fi
    if (( i + 2 < n )); then out+=${t:v&63:1}; else out+='='; fi
  done
  _rsp_reply=$out
}

# _rsp_elapsed MS: "4s", "1m05s" or "2h03m".
_rsp_elapsed() {
  local s=$(( $1 / 1000 ))
  if (( s < 60 )); then
    _rsp_reply="${s}s"
  elif (( s < 3600 )); then
    printf -v _rsp_reply '%dm%02ds' $(( s / 60 )) $(( s % 60 ))
  else
    printf -v _rsp_reply '%dh%02dm' $(( s / 3600 )) $(( s % 3600 / 60 ))
  fi
}

# _rsp_threshold_ms: RSP_THRESHOLD in whole milliseconds (default 2000).
_rsp_threshold_ms() {
  local v=${RSP_THRESHOLD-} int frac=
  _rsp_reply=2000
  [[ -n $v && $v != *[!${_rsp_digits}.]* && $v != *.*.* && $v != . ]] || return 0
  int=${v%%.*}
  [[ $v == *.* ]] && frac=${v#*.}
  frac=${frac:0:3}
  while (( ${#frac} < 3 )); do frac+=0; done
  _rsp_reply=$(( 10#${int:-0} * 1000 + 10#$frac ))
}

# _rsp_signame CODE: the name of the signal behind exit code CODE (> 128).
_rsp_signame() {
  local n=$(( $1 - 128 )) name=
  if (( n >= 1 && n < 128 )); then
    name=$(builtin kill -l "$n" 2>/dev/null)
  fi
  name=${name#SIG}
  if [[ -n $name && $name != *[!ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+-]* ]]; then
    _rsp_reply=SIG$name
  else
    _rsp_reply="signal $n"
  fi
}

# _rsp_ignored NAME: status 0 when NAME is on the ignore list.
_rsp_ignored() {
  [[ -n $1 ]] || return 1
  local list=${RSP_IGNORE:-$_rsp_default_ignore}
  list=" $list ${RSP_IGNORE_EXTRA-} "
  list=${list//[$'\t\n']/ }
  [[ $list == *" $1 "* ]]
}

_rsp_emit() {
  printf '\033]7501;%s\033\\' "$1"
}

# _rsp_report_working LINE APP
_rsp_report_working() {
  _rsp_text "$1"
  _rsp_b64 "$_rsp_reply"
  _rsp_emit "state=working:app=$2:msg=$_rsp_reply"
}

_rsp_report_clear() {
  _rsp_emit "state=clear"
  _rsp_shown=0
}

# _rsp_report_final CODE MS APP: the result of a finished command.
_rsp_report_final() {
  local code=$1 ms=$2 app=$3 state msg e dot=$'\xc2\xb7'
  _rsp_threshold_ms
  if (( ms < _rsp_reply )); then
    _rsp_report_clear
    return 0
  fi
  _rsp_elapsed "$ms"
  e=$_rsp_reply
  if (( code == 0 )); then
    if [[ ${RSP_KEEP_SUCCESS-} == 0 ]]; then
      _rsp_report_clear
      return 0
    fi
    state=done msg="ok $dot $e"
  elif (( code <= 128 )); then
    state=error msg="exit $code $dot $e"
  else
    _rsp_signame "$code"
    state=idle msg="$_rsp_reply $dot $e"
  fi
  _rsp_b64 "$msg"
  _rsp_emit "state=$state:app=$app:msg=$_rsp_reply"
  _rsp_shown=1
}

# _rsp_now_ms: the wall clock in milliseconds. bash 3.2 and 4 have only
# whole seconds.
_rsp_now_ms() {
  if [[ -n ${EPOCHREALTIME-} ]]; then
    local t=$EPOCHREALTIME frac
    frac=${t#*[.,]}000
    _rsp_reply=$(( ${t%%[.,]*} * 1000 + 10#${frac:0:3} ))
  else
    _rsp_reply=$(( SECONDS * 1000 ))
  fi
}

# _rsp_preexec LINE [NAME_SOURCE]: before each command. LINE is what the user
# typed; the program name comes from NAME_SOURCE when given.
_rsp_preexec() {
  _rsp_program "${2-$1}"
  if _rsp_ignored "$_rsp_reply"; then
    (( _rsp_shown )) && _rsp_report_clear
    _rsp_start=
    return 0
  fi
  _rsp_app "$_rsp_reply"
  _rsp_cur_app=$_rsp_reply
  _rsp_report_working "$1" "$_rsp_cur_app"
  _rsp_now_ms
  _rsp_start=$_rsp_reply
}

# First thing before each prompt: keep the exit code.
_rsp_capture() {
  _rsp_status=$?
  _rsp_armed=0
}

# Last thing before each prompt: report the result, then wait for the next
# command.
_rsp_precmd() {
  local code=$_rsp_status ms
  if [[ -n ${_rsp_start-} ]]; then
    _rsp_now_ms
    ms=$(( _rsp_reply - _rsp_start ))
    _rsp_start=
    _rsp_report_final "$code" "$ms" "$_rsp_cur_app"
  fi
  _rsp_armed=1
}

# The DEBUG trap, when bash-preexec is not loaded. Runs before every simple
# command; acts on the first one after a prompt.
_rsp_debug_trap() {
  local cmd=$BASH_COMMAND line
  [[ ${_rsp_armed-} == 1 ]] || return 0
  # An empty line runs PROMPT_COMMAND straight away: stay armed.
  [[ $cmd == _rsp_capture ]] && return 0
  _rsp_armed=0
  line=$(HISTTIMEFORMAT= builtin history 1)
  line=${line#"${line%%[![:space:]]*}"}
  line=${line#*[[:space:]]}
  line=${line#"${line%%[![:space:]]*}"}
  [[ -n $line ]] || line=$cmd
  _rsp_preexec "$line" "$cmd"
}

# Hooks only in interactive shells, and only once.
[[ $- == *i* ]] || return 0
[[ -n ${_rsp_loaded-} ]] && return 0
_rsp_loaded=1

if declare -p preexec_functions >/dev/null 2>&1; then
  preexec_functions+=(_rsp_preexec)
  precmd_functions=(_rsp_capture ${precmd_functions[@]+"${precmd_functions[@]}"} _rsp_precmd)
elif [[ -z $(trap -p DEBUG) ]]; then
  trap '_rsp_debug_trap' DEBUG
  if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == 'declare -a'* ]]; then
    PROMPT_COMMAND=(_rsp_capture ${PROMPT_COMMAND[@]+"${PROMPT_COMMAND[@]}"} _rsp_precmd)
  else
    PROMPT_COMMAND="_rsp_capture${PROMPT_COMMAND:+;$PROMPT_COMMAND};_rsp_precmd"
  fi
fi
