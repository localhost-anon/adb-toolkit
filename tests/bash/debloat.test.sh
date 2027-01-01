#!/usr/bin/env bash
# tests/bash/debloat.test.sh -- unit tests for debloat/debloat.sh's helper
# functions (debloat_valid_list, debloat_sha256_file, debloat_pkg_state,
# debloat_state_key).
#
# Sourced by tests/bash/run.sh, which has already sourced bin/lib/common.sh
# and defines assert_eq/assert_ne/assert_true/assert_contains plus
# $repo_root. Every function here named test_* is discovered and run by
# run.sh (in definition order via `declare -F`).
#
# debloat/debloat.sh is normally a standalone CLI script (it parses "$@"
# and calls atk_die/exit unconditionally once sourced with real args), so
# it cannot be sourced directly the way common.sh is. Instead it honors
# DEBLOAT_TEST_SOURCE=1, which makes it return immediately after defining
# the helper functions below -- see the guard near the top of that file.
#
# shellcheck disable=SC2154 # repo_root is set by tests/bash/run.sh before
# this file is sourced.

DEBLOAT_TEST_SOURCE=1
export DEBLOAT_TEST_SOURCE
# shellcheck source=/dev/null
. "$repo_root/debloat/debloat.sh"
unset DEBLOAT_TEST_SOURCE

# ---------------------------------------------------------------------------
# debloat_valid_list
# ---------------------------------------------------------------------------

test_valid_list_accepts_vendor_skin_name() {
  debloat_valid_list "samsung/oneui/safe"
  assert_eq 0 "$?" "samsung/oneui/safe is a valid list name"
}

test_valid_list_accepts_test_mini() {
  debloat_valid_list "test/mini"
  assert_eq 0 "$?" "test/mini is a valid list name"
}

test_valid_list_accepts_simple_name() {
  debloat_valid_list "safe"
  assert_eq 0 "$?" "bare name with no slashes is valid"
}

test_valid_list_rejects_empty() {
  debloat_valid_list ""
  assert_eq 1 "$?" "empty name is rejected"
}

test_valid_list_rejects_leading_slash() {
  debloat_valid_list "/etc/passwd"
  assert_eq 1 "$?" "leading slash is rejected"
}

test_valid_list_rejects_trailing_slash() {
  debloat_valid_list "samsung/"
  assert_eq 1 "$?" "trailing slash is rejected"
}

test_valid_list_rejects_dotdot() {
  debloat_valid_list "../../etc/passwd"
  assert_eq 1 "$?" "path traversal via .. is rejected"
}

test_valid_list_rejects_double_slash() {
  debloat_valid_list "samsung//oneui"
  assert_eq 1 "$?" "double slash is rejected"
}

test_valid_list_rejects_disallowed_chars() {
  debloat_valid_list "samsung/one ui/safe"
  assert_eq 1 "$?" "space is a disallowed character"
}

test_valid_list_rejects_shell_metachars() {
  # shellcheck disable=SC2016 # intentionally literal: asserting that
  # debloat_valid_list rejects this string, not that it would expand.
  debloat_valid_list 'samsung/$(whoami)'
  assert_eq 1 "$?" "shell metacharacters are rejected"
}

# ---------------------------------------------------------------------------
# debloat_sha256_file
# ---------------------------------------------------------------------------

test_sha256_file_matches_known_digest() {
  f=$(mktemp)
  printf 'hello world\n' >"$f"
  got=$(debloat_sha256_file "$f")
  # sha256("hello world\n")
  assert_eq "a948904f2f0f479b8f8197694b30184b0d2ed1c1cd2a1ec0fb85d299a192a447" "$got" "sha256 digest matches known value for 'hello world'"
  rm -f "$f"
}

test_sha256_file_is_deterministic() {
  f=$(mktemp)
  printf 'com.test.a\ncom.test.b\n' >"$f"
  a=$(debloat_sha256_file "$f")
  b=$(debloat_sha256_file "$f")
  assert_eq "$a" "$b" "sha256 digest is stable across repeated calls on unchanged file"
  rm -f "$f"
}

# ---------------------------------------------------------------------------
# debloat_pkg_state
# ---------------------------------------------------------------------------

test_pkg_state_disabled() {
  debloat_disabled_raw="com.test.alreadydisabled"
  debloat_enabled_raw="com.test.willdisable"
  got=$(debloat_pkg_state "com.test.alreadydisabled")
  assert_eq "disabled" "$got" "package present in disabled set reports disabled"
}

test_pkg_state_enabled() {
  # shellcheck disable=SC2034 # read by debloat_pkg_state (debloat.sh)
  debloat_disabled_raw="com.test.alreadydisabled"
  # shellcheck disable=SC2034 # read by debloat_pkg_state (debloat.sh)
  debloat_enabled_raw="com.test.willdisable"
  got=$(debloat_pkg_state "com.test.willdisable")
  assert_eq "enabled" "$got" "package present in enabled set reports enabled"
}

test_pkg_state_absent() {
  # shellcheck disable=SC2034 # read by debloat_pkg_state (debloat.sh)
  debloat_disabled_raw="com.test.alreadydisabled"
  # shellcheck disable=SC2034 # read by debloat_pkg_state (debloat.sh)
  debloat_enabled_raw="com.test.willdisable"
  got=$(debloat_pkg_state "com.test.absent")
  assert_eq "absent" "$got" "package in neither set reports absent"
}

# ---------------------------------------------------------------------------
# debloat_state_key
# ---------------------------------------------------------------------------

test_state_key_uses_profile_when_set() {
  # shellcheck disable=SC2034 # read by debloat_state_key (debloat.sh)
  ATK_PROFILE="myprofile"
  got=$(debloat_state_key "1234567890")
  unset ATK_PROFILE
  assert_eq "myprofile" "$got" "state key prefers ATK_PROFILE over serial hash when set"
}

test_state_key_falls_back_to_serial_hash() {
  unset ATK_PROFILE 2>/dev/null || true
  got=$(debloat_state_key "1234567890")
  assert_eq "1234567890" "$got" "state key falls back to serial hash arg when no profile"
}
