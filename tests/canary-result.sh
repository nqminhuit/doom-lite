#!/usr/bin/env bash
# Reader for the canary result file `doom bump --canary` writes ($DOOM_CANARY_RESULT; format in `doom-packages--write-canary-result`).
# Source it; it only defines functions.

# canary_result_get FILE KEY: print the value of the last KEY=... line; fail if there is none.
canary_result_get() {
  local line value found=1
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line == "$2="* ]]; then value=${line#"$2="}; found=0; fi
  done <"$1" 2>/dev/null
  [[ $found -eq 0 ]] && printf '%s\n' "$value"
  return "$found"
}

# canary_result_pins FILE: print each pin as `REPO OLD NEW`.
canary_result_pins() {
  local line
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line == pin=* ]] && printf '%s\n' "${line#pin=}"
  done <"$1" 2>/dev/null
  return 0
}
