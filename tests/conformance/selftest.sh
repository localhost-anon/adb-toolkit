#!/usr/bin/env bash
# tests/conformance/selftest.sh — regression test for env isolation between
# conformance cases (see run.sh's per-case `env` handling).
#
# Bug it guards against: run.sh (and run.ps1) used to `export`/
# [Environment]::SetEnvironmentVariable a case's `env` block directly into
# the runner's own environment and never cleared those vars between cases.
# A later case with no `env` block (or a different one) would then silently
# inherit an earlier case's extra env vars.
#
# How it works: this script stages a temporary two-case JSON file into an
# isolated TEMP directory and invokes run.sh with --cases-dir pointed at
# that directory, so it exercises ONLY this staged case (never the real
# cases/*.json, which need bin/ tool binaries this script doesn't provide).
# Case 1 sets env ATK_SELFTEST=1 and echoes it; case 2 has no `env` block
# and echoes the same var, expecting it to read as unset. If case 2 sees
# "1" instead of "unset", env leaked across cases and this script fails.
#
# The staged temp directory is removed on exit (success or failure) via
# trap, so a normal `bash tests/conformance/run.sh <bin-dir>` run is
# unaffected.
#
# Usage: bash tests/conformance/selftest.sh
# Exits 0 on pass, nonzero on failure (either an unexpected FAIL from the
# staged cases, or their PASS lines missing from run.sh's output).
#
# To confirm this test actually catches the bug: temporarily revert the
# env-isolation fix in run.sh (re-introduce unconditional `export` with no
# unset-before-apply) and re-run this script — it must fail.

set -u

self_dir=$(cd "$(dirname "$0")" && pwd)
shim_dir="$self_dir/../shim"
staged_dir=$(mktemp -d 2>/dev/null || mktemp -d -t atkconfself)
staged_case="$staged_dir/zzz-selftest-env-isolation.json"

# shellcheck disable=SC2329 # invoked indirectly via trap below
cleanup() {
  rm -rf "$staged_dir"
}
trap cleanup EXIT

cat >"$staged_case" <<'EOF'
[
  {
    "name": "selftest-env-case1-sets-var",
    "adb_fixture": "one-wireless",
    "env": { "ATK_SELFTEST": "1" },
    "command": ["sh", "-c", "echo ${ATK_SELFTEST:-unset}"],
    "expected_exit_code": 0,
    "expected_stdout_regex": "^1$"
  },
  {
    "name": "selftest-env-case2-must-not-inherit",
    "adb_fixture": "one-wireless",
    "command": ["sh", "-c", "echo ${ATK_SELFTEST:-unset}"],
    "expected_exit_code": 0,
    "expected_stdout_regex": "^unset$"
  }
]
EOF

output=$(bash "$self_dir/run.sh" --cases-dir "$staged_dir" "$shim_dir" 2>&1)
status=$?

echo "$output"

ok=1

if ! printf '%s\n' "$output" | grep -q '^PASS selftest-env-case1-sets-var$'; then
  echo "selftest FAIL: case1 (sets ATK_SELFTEST) did not pass" >&2
  ok=0
fi

if ! printf '%s\n' "$output" | grep -q '^PASS selftest-env-case2-must-not-inherit$'; then
  echo "selftest FAIL: case2 (must not inherit ATK_SELFTEST from case1) did not pass -- env leaked across cases" >&2
  ok=0
fi

if [ "$ok" != "1" ]; then
  echo "selftest: FAILED" >&2
  exit 1
fi

if [ "$status" -ne 0 ]; then
  # Some other unrelated case in cases/ failed; still a real failure of the
  # full suite, surface it.
  echo "selftest: run.sh exited nonzero ($status) -- see output above" >&2
  exit 1
fi

echo "selftest: PASSED (env isolation between cases confirmed)"
exit 0
