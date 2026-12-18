#!/usr/bin/env bash
## Minimal assert helpers for plain-bash tests
T_PASS=0
T_FAIL=0

pass() { T_PASS=$(( T_PASS + 1 )); echo "  ok   - $1"; }
fail() { T_FAIL=$(( T_FAIL + 1 )); echo "  FAIL - $1"; }

assert_eq() {
   ## assert_eq <expected> <actual> <name>
   if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3 (expected '$1', got '$2')"; fi
}

assert_contains() {
   ## assert_contains <haystack> <needle> <name>
   if [[ "$1" == *"$2"* ]]; then pass "$3"; else fail "$3 ('$1' does not contain '$2')"; fi
}

t_summary() {
   echo "passed: ${T_PASS}, failed: ${T_FAIL}"
   [[ "${T_FAIL}" -eq 0 ]]
}
