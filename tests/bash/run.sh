#!/usr/bin/env bash
# tests/bash/run.sh — unit test harness for bash/*.test.sh files.
#
# Usage: bash tests/bash/run.sh
#
# Runs every tests/bash/*.test.sh file. Each test file is a plain bash
# script that calls the `assert_*` helpers defined below (sourced into the
# test file's environment) to record pass/fail. A test file may define any
# number of shell functions matching `test_*`; run.sh discovers and calls
# each one in the order it was defined (via `declare -F`). Test functions
# are called directly (not in a subshell) so assertion counts accumulate
# into this script's $total/$failed; a test that needs isolated env vars
# should unset them itself (e.g. in a trap) rather than rely on subshells.
#
# bash 3.2 COMPATIBILITY REQUIRED (see tests/shim/adb header comment): no
# associative arrays, no mapfile/readarray, no ${var^^}/${var,,}.

set -u

# shellcheck disable=SC2329 # assert_eq/assert_ne/assert_true/assert_contains
# are invoked indirectly, from tests/bash/*.test.sh files sourced below.

self_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$self_dir/../.." && pwd)

# shellcheck source=/dev/null
. "$repo_root/bin/lib/common.sh"

total=0
failed=0
current_test=""

# assert_eq <expected> <actual> <msg>
# shellcheck disable=SC2329 # invoked indirectly from tests/bash/*.test.sh
assert_eq() {
  expected=$1
  actual=$2
  msg=${3:-}
  total=$((total + 1))
  if [ "$expected" = "$actual" ]; then
    printf 'ok - %s: %s\n' "$current_test" "$msg"
  else
    failed=$((failed + 1))
    printf 'not ok - %s: %s (expected=%q actual=%q)\n' "$current_test" "$msg" "$expected" "$actual"
  fi
}

# assert_ne <not-expected> <actual> <msg>
# shellcheck disable=SC2329 # invoked indirectly from tests/bash/*.test.sh
assert_ne() {
  not_expected=$1
  actual=$2
  msg=${3:-}
  total=$((total + 1))
  if [ "$not_expected" != "$actual" ]; then
    printf 'ok - %s: %s\n' "$current_test" "$msg"
  else
    failed=$((failed + 1))
    printf 'not ok - %s: %s (both=%q)\n' "$current_test" "$msg" "$actual"
  fi
}

# assert_true <exit-code> <msg>
# shellcheck disable=SC2329 # invoked indirectly from tests/bash/*.test.sh
assert_true() {
  code=$1
  msg=${2:-}
  total=$((total + 1))
  if [ "$code" -eq 0 ]; then
    printf 'ok - %s: %s\n' "$current_test" "$msg"
  else
    failed=$((failed + 1))
    printf 'not ok - %s: %s (exit=%s, expected 0)\n' "$current_test" "$msg" "$code"
  fi
}

# assert_contains <haystack> <needle> <msg>
# shellcheck disable=SC2329 # invoked indirectly from tests/bash/*.test.sh
assert_contains() {
  haystack=$1
  needle=$2
  msg=${3:-}
  total=$((total + 1))
  case "$haystack" in
    *"$needle"*)
      printf 'ok - %s: %s\n' "$current_test" "$msg"
      ;;
    *)
      failed=$((failed + 1))
      printf 'not ok - %s: %s (haystack=%q does not contain needle=%q)\n' "$current_test" "$msg" "$haystack" "$needle"
      ;;
  esac
}

run_one_file() {
  test_file=$1
  # Snapshot test_* functions defined before sourcing, so that only the
  # functions this file newly defines get run under its label below --
  # `declare -F` otherwise lists every test_* function defined so far in
  # this (non-subshell) process, which would silently re-run every prior
  # file's tests again under each subsequent file's name.
  before_fns=$(declare -F | awk '{print $3}' | grep '^test_')
  # shellcheck source=/dev/null
  . "$test_file"

  after_fns=$(declare -F | awk '{print $3}' | grep '^test_')
  fn_list=$(comm -13 <(printf '%s\n' "$before_fns" | sort) <(printf '%s\n' "$after_fns" | sort))
  for fn in $fn_list; do
    current_test="$(basename "$test_file"):$fn"
    "$fn"
  done
}

for f in "$self_dir"/*.test.sh; do
  [ -e "$f" ] || continue
  run_one_file "$f"
done

echo "----"
echo "$total assertion(s), $failed failed"
if [ "$failed" -ne 0 ]; then
  exit 1
fi
exit 0
