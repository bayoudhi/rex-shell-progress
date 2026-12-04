# A minimal stand-in for bash-preexec (https://github.com/rcaloras/bash-preexec):
# the same preexec_functions and precmd_functions arrays, driven the same way.
preexec_functions=()
precmd_functions=()
__bp_armed=0
__bp_set_ret_value() { return ${1:-0}; }
__bp_debug() {
  [[ "$__bp_armed" == 1 ]] || return 0
  __bp_armed=0
  local line
  line="$(HISTTIMEFORMAT= history 1)"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line#* }"
  line="${line#"${line%%[![:space:]]*}"}"
  local f
  for f in "${preexec_functions[@]}"; do "$f" "$line"; done
}
__bp_precmd() {
  local ret=$?
  local f
  for f in "${precmd_functions[@]}"; do
    __bp_set_ret_value "$ret"
    "$f"
  done
  __bp_armed=1
}
trap '__bp_debug' DEBUG
PROMPT_COMMAND='__bp_precmd'
