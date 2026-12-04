# A minimal stand-in for bash-preexec (https://github.com/rcaloras/bash-preexec),
# shaped like upstream 0.6 where it matters here: the arrays are not declared
# when it is sourced; it installs its DEBUG trap at the first prompt, keeping
# the rest of PROMPT_COMMAND; it skips commands that are in PROMPT_COMMAND
# (and stops waiting for the user's command when it meets one); it reads the
# typed line from `history 1`, keeping leading spaces; and it sets $? for each
# precmd function.
bash_preexec_imported="defined"
__bp_mode=
__bp_ret=0
__bp_set_ret_value() { return ${1:-0}; }
__bp_in_prompt_command() {
  local IFS=$'\n;' part cmd=$1
  for part in $PROMPT_COMMAND; do
    part=${part#"${part%%[![:space:]]*}"}
    part=${part%"${part##*[![:space:]]}"}
    [[ -n $part && $part == "$cmd" ]] && return 0
  done
  return 1
}
__bp_debug() {
  local last=$1
  [[ -n $COMP_LINE ]] && return
  [[ -n $__bp_mode ]] || return
  __bp_mode=
  __bp_in_prompt_command "$BASH_COMMAND" && return
  local line
  line=$(HISTTIMEFORMAT= builtin history 1)
  line=${line#*[[:digit:]][* ] }
  local f
  for f in ${preexec_functions[@]+"${preexec_functions[@]}"}; do "$f" "$line"; done
  : "$last"
}
__bp_precmd() {
  __bp_ret=$?
  local f
  for f in ${precmd_functions[@]+"${precmd_functions[@]}"}; do
    __bp_set_ret_value "$__bp_ret"
    "$f"
  done
}
__bp_interactive_mode() { __bp_mode=on; }
__bp_install() {
  local rest=${PROMPT_COMMAND//__bp_install/:}
  trap '__bp_debug "$_"' DEBUG
  PROMPT_COMMAND=$'__bp_precmd\n'"$rest"$'\n__bp_interactive_mode'
  __bp_precmd
  __bp_interactive_mode
}
PROMPT_COMMAND="${PROMPT_COMMAND:+$PROMPT_COMMAND$'\n'}__bp_install"
