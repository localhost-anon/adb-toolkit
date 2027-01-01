#!/usr/bin/env bash
# tests/bash/common.test.sh — unit tests for bin/lib/common.sh.
#
# Sourced by tests/bash/run.sh, which has already sourced bin/lib/common.sh
# and defines assert_eq/assert_ne/assert_true/assert_contains plus
# $repo_root. Every function here named test_* is discovered and run by
# run.sh (in definition order via `declare -F`).
#
# Tests that exercise a code path ending in `atk_die` (which calls `exit`)
# MUST run that path in a child process (env -i ... bash -c '...') rather
# than call the function directly in-process, or they would terminate the
# whole test run. See test_confirm_non_tty_without_yes and
# test_resolve_device_no_devices below.
#
# shellcheck disable=SC2154 # repo_root is set by tests/bash/run.sh before
# this file is sourced.

# atk_test_tmp_home — fresh, isolated $HOME for a subprocess test so
# atk_cache_dir/atk_config_dir writes never touch the real user's dirs.
atk_test_tmp_home() {
  mktemp -d 2>/dev/null || mktemp -d -t atkhome
}

# ---------------------------------------------------------------------------
# atk_parse_config
# ---------------------------------------------------------------------------

test_parse_config_valid() {
  cfg=$(mktemp)
  cat >"$cfg" <<'EOF'
DEVICE_GUID=adb-TESTGUID-abcdef
DEVICE_SERIAL=192.168.1.50:40001
MODEL_TAG=model:TestModel
EXPECTED_MANUFACTURER=TestCorp
EXPECTED_MODEL=TestModel
EXPECTED_FINGERPRINT_PREFIX=testcorp/test
EOF
  atk_parse_config "$cfg"
  rc=$?
  assert_eq 0 "$rc" "valid config parses with rc 0"
  assert_eq "adb-TESTGUID-abcdef" "$CFG_DEVICE_GUID" "CFG_DEVICE_GUID set"
  assert_eq "192.168.1.50:40001" "$CFG_DEVICE_SERIAL" "CFG_DEVICE_SERIAL set"
  assert_eq "TestModel" "$CFG_EXPECTED_MODEL" "CFG_EXPECTED_MODEL set"
  rm -f "$cfg"
}

test_write_config_unknown_key_aborts_before_writing() {
  tmp_dir=$(mktemp -d)
  dest="$tmp_dir/device.cfg"
  atk_write_config "$dest" DEVICE_GUID "some-guid" INJECTED "evil-value"
  rc=$?
  assert_eq 2 "$rc" "atk_write_config with an unknown 2nd key -> rc 2"
  [ ! -e "$dest" ]
  assert_true $? "unknown key aborts before dest is created (no partial DEVICE_GUID line)"
  rm -rf "$tmp_dir"
}

test_write_config_valid_pairs_round_trip() {
  tmp_dir=$(mktemp -d)
  dest="$tmp_dir/device.cfg"
  atk_write_config "$dest" DEVICE_GUID "adb-TESTGUID-abcdef" EXPECTED_MODEL "TestModel"
  rc=$?
  assert_eq 0 "$rc" "atk_write_config with two valid keys -> rc 0"
  [ -e "$dest" ]
  assert_true $? "dest created on successful write"
  atk_parse_config "$dest"
  assert_eq "adb-TESTGUID-abcdef" "$CFG_DEVICE_GUID" "round-trip: CFG_DEVICE_GUID set"
  assert_eq "TestModel" "$CFG_EXPECTED_MODEL" "round-trip: CFG_EXPECTED_MODEL set"
  rm -rf "$tmp_dir"
}

test_parse_config_unknown_key() {
  cfg=$(mktemp)
  printf 'DEVICE_GUID=abc\nNOT_A_REAL_KEY=xyz\n' >"$cfg"
  atk_parse_config "$cfg" 2>/dev/null
  assert_eq 2 "$?" "unknown key -> rc 2"
  rm -f "$cfg"
}

test_parse_config_duplicate_key() {
  cfg=$(mktemp)
  printf 'DEVICE_GUID=abc\nDEVICE_GUID=def\n' >"$cfg"
  atk_parse_config "$cfg" 2>/dev/null
  assert_eq 2 "$?" "duplicate key -> rc 2"
  rm -f "$cfg"
}

test_parse_config_command_substitution_dollar_paren() {
  cfg=$(mktemp)
  # shellcheck disable=SC2016 # intentionally literal: we're writing the
  # forbidden $(...) syntax into a fixture file, not expanding it here.
  printf 'DEVICE_GUID=$(whoami)\n' >"$cfg"
  atk_parse_config "$cfg" 2>/dev/null
  # shellcheck disable=SC2016
  assert_eq 2 "$?" '$(...) command substitution -> rc 2'
  rm -f "$cfg"
}

test_parse_config_backtick() {
  cfg=$(mktemp)
  # shellcheck disable=SC2016 # intentionally literal fixture content
  printf 'DEVICE_GUID=`whoami`\n' >"$cfg"
  atk_parse_config "$cfg" 2>/dev/null
  assert_eq 2 "$?" "backtick substitution -> rc 2"
  rm -f "$cfg"
}

test_parse_config_control_char() {
  cfg=$(mktemp)
  printf 'DEVICE_GUID=abc\001def\n' >"$cfg"
  atk_parse_config "$cfg" 2>/dev/null
  assert_eq 2 "$?" "control char -> rc 2"
  rm -f "$cfg"
}

test_parse_config_malformed_line() {
  cfg=$(mktemp)
  printf 'this line has no equals sign\n' >"$cfg"
  atk_parse_config "$cfg" 2>/dev/null
  assert_eq 2 "$?" "malformed line (no '=') -> rc 2"
  rm -f "$cfg"
}

test_parse_config_crlf_accepted_and_stripped() {
  cfg=$(mktemp)
  printf 'DEVICE_GUID=abc123\r\nDEVICE_SERIAL=192.168.1.50:40001\r\n' >"$cfg"
  atk_parse_config "$cfg" 2>/dev/null
  rc=$?
  assert_eq 0 "$rc" "CRLF line endings accepted -> rc 0"
  assert_eq "abc123" "$CFG_DEVICE_GUID" "CRLF stripped from parsed value"
  rm -f "$cfg"
}

# ---------------------------------------------------------------------------
# atk_valid_package
# ---------------------------------------------------------------------------

test_valid_package_accept() {
  atk_valid_package "com.foo.bar"
  assert_eq 0 "$?" "com.foo.bar is a valid package name"
}

test_valid_package_reject_no_dot() {
  atk_valid_package "com"
  assert_ne 0 "$?" "'com' (no dot) is rejected"
}

test_valid_package_reject_empty_segment() {
  atk_valid_package "com..b"
  assert_ne 0 "$?" "'com..b' (empty segment) is rejected"
}

test_valid_package_reject_shell_metachars() {
  atk_valid_package "evil;rm"
  assert_ne 0 "$?" "'evil;rm' is rejected"
}

# ---------------------------------------------------------------------------
# atk_confirm
# ---------------------------------------------------------------------------

test_confirm_non_tty_without_yes() {
  out=$(env -i PATH="/usr/bin:/bin" bash -c ". '$repo_root/bin/lib/common.sh'; atk_confirm 'proceed?'" </dev/null 2>&1)
  rc=$?
  assert_eq 8 "$rc" "atk_confirm non-TTY without ATK_YES -> exit 8"
  assert_contains "$out" "CONFIRMATION_REQUIRED" "non-TTY confirm mentions CONFIRMATION_REQUIRED"
}

test_confirm_non_tty_with_yes() {
  rc=$(env -i PATH="/usr/bin:/bin" ATK_YES=1 bash -c ". '$repo_root/bin/lib/common.sh'; atk_confirm 'proceed?'; echo \$?" </dev/null 2>/dev/null)
  assert_eq 0 "$rc" "atk_confirm with ATK_YES=1 auto-confirms (rc 0)"
}

# ---------------------------------------------------------------------------
# atk_json_escape
# ---------------------------------------------------------------------------

test_json_escape_quotes_and_newlines() {
  input=$(printf 'He said "hi"\nline2')
  result=$(atk_json_escape "$input")
  expected='He said \"hi\"\nline2'
  assert_eq "$expected" "$result" "quotes and newlines escaped"
}

test_json_escape_backslash() {
  result=$(atk_json_escape 'a\b')
  assert_eq 'a\\b' "$result" "backslash escaped"
}

# ---------------------------------------------------------------------------
# atk_resolve_device (via tests/shim/adb + fixtures)
# ---------------------------------------------------------------------------

test_resolve_device_one_wireless() {
  tmp_home=$(atk_test_tmp_home)
  out=$(env -i \
    PATH="$repo_root/tests/shim:/usr/bin:/bin" \
    HOME="$tmp_home" \
    ADB_FIXTURE=one-wireless \
    bash -c ". '$repo_root/bin/lib/common.sh'; atk_resolve_device" 2>/dev/null)
  rc=$?
  assert_eq 0 "$rc" "resolve_device with one-wireless fixture -> rc 0"
  assert_eq "192.168.1.50:40001" "$out" "resolve_device returns fixture endpoint"
  rm -rf "$tmp_home"
}

test_resolve_device_no_devices() {
  tmp_home=$(atk_test_tmp_home)
  env -i \
    PATH="$repo_root/tests/shim:/usr/bin:/bin" \
    HOME="$tmp_home" \
    ADB_FIXTURE=no-devices \
    bash -c ". '$repo_root/bin/lib/common.sh'; atk_resolve_device >/dev/null 2>/dev/null" </dev/null
  rc=$?
  assert_eq 3 "$rc" "resolve_device with no-devices fixture -> exit 3"
  rm -rf "$tmp_home"
}

# ---------------------------------------------------------------------------
# atk_cache_dir / atk_config_dir smoke
# ---------------------------------------------------------------------------

test_resolve_device_mdns_only() {
  tmp_home=$(atk_test_tmp_home)
  cfg=$(mktemp)
  printf 'DEVICE_GUID=adb-TESTGUID-abcdef\n' >"$cfg"
  out=$(env -i \
    PATH="$repo_root/tests/shim:/usr/bin:/bin" \
    HOME="$tmp_home" \
    ADB_FIXTURE=mdns-only \
    bash -c ". '$repo_root/bin/lib/common.sh'; atk_parse_config '$cfg' >/dev/null; atk_resolve_device" 2>/dev/null)
  rc=$?
  assert_eq 0 "$rc" "resolve_device via mdns-only fixture -> rc 0"
  assert_eq "192.168.1.60:41001" "$out" "resolve_device returns mdns-discovered endpoint"
  rm -rf "$tmp_home"
  rm -f "$cfg"
}

# ---------------------------------------------------------------------------
# atk_resolve_device -- cached-endpoint branch
# ---------------------------------------------------------------------------

test_resolve_device_cache_used_when_identity_matches() {
  tmp_home=$(atk_test_tmp_home)
  cfg=$(mktemp)
  printf 'EXPECTED_MODEL=TestModel\n' >"$cfg"
  shim_log=$(mktemp)
  out=$(env -i \
    PATH="$repo_root/tests/shim:/usr/bin:/bin" \
    HOME="$tmp_home" \
    ADB_FIXTURE=cached-match \
    ADB_SHIM_LOG="$shim_log" \
    bash -c "
      . '$repo_root/bin/lib/common.sh'
      atk_parse_config '$cfg' >/dev/null
      cache_dir=\$(atk_cache_dir)
      printf '192.168.1.50:40001\t0\n' >\"\$cache_dir/default.endpoint\"
      atk_resolve_device
    " 2>/dev/null)
  rc=$?
  assert_eq 0 "$rc" "resolve_device with matching cached identity -> rc 0"
  assert_eq "192.168.1.50:40001" "$out" "resolve_device returns cached endpoint on identity match"
  assert_contains "$(cat "$shim_log")" "getprop" "cache-verify branch calls getprop to re-verify identity"
  rm -rf "$tmp_home"
  rm -f "$cfg" "$shim_log"
}

test_resolve_device_cache_rejected_when_identity_mismatches() {
  tmp_home=$(atk_test_tmp_home)
  cfg=$(mktemp)
  printf 'EXPECTED_MODEL=TestModel\n' >"$cfg"
  shim_log=$(mktemp)
  env -i \
    PATH="$repo_root/tests/shim:/usr/bin:/bin" \
    HOME="$tmp_home" \
    ADB_FIXTURE=wrong-model \
    ADB_SHIM_LOG="$shim_log" \
    bash -c "
      . '$repo_root/bin/lib/common.sh'
      atk_parse_config '$cfg' >/dev/null
      cache_dir=\$(atk_cache_dir)
      printf '192.168.1.50:40001\t0\n' >\"\$cache_dir/default.endpoint\"
      atk_resolve_device >/dev/null 2>/dev/null
    " </dev/null
  rc=$?
  assert_eq 3 "$rc" "resolve_device with mismatched cached identity -> exit 3 (cache not trusted)"
  assert_contains "$(cat "$shim_log")" "getprop" "cache-verify branch calls getprop before rejecting stale cache"
  rm -rf "$tmp_home"
  rm -f "$cfg" "$shim_log"
}

# ---------------------------------------------------------------------------
# atk_resolve_device / atk_common_flags -- profile name validation
# ---------------------------------------------------------------------------

test_common_flags_profile_path_traversal_rejected() {
  out=$(env -i PATH="/usr/bin:/bin" bash -c ". '$repo_root/bin/lib/common.sh'; atk_common_flags --profile ../evil" 2>&1)
  rc=$?
  assert_eq 2 "$rc" "--profile ../evil -> exit 2"
  assert_contains "$out" "INVALID_PROFILE" "path traversal profile mentions INVALID_PROFILE"
}

test_common_flags_profile_slash_rejected() {
  out=$(env -i PATH="/usr/bin:/bin" bash -c ". '$repo_root/bin/lib/common.sh'; atk_common_flags --profile 'a/b'" 2>&1)
  rc=$?
  assert_eq 2 "$rc" "--profile a/b -> exit 2"
  assert_contains "$out" "INVALID_PROFILE" "slash in profile mentions INVALID_PROFILE"
}

test_common_flags_profile_valid_accepted() {
  rc=$(env -i PATH="/usr/bin:/bin" bash -c ". '$repo_root/bin/lib/common.sh'; atk_common_flags --profile phone-1; echo \$?" 2>/dev/null)
  assert_eq 0 "$rc" "--profile phone-1 accepted (rc 0, proceeds to resolution)"
}

test_resolve_device_defensive_profile_traversal_rejected() {
  tmp_home=$(atk_test_tmp_home)
  env -i \
    PATH="$repo_root/tests/shim:/usr/bin:/bin" \
    HOME="$tmp_home" \
    ADB_FIXTURE=no-devices \
    ATK_PROFILE="../evil" \
    bash -c ". '$repo_root/bin/lib/common.sh'; atk_resolve_device >/dev/null 2>/dev/null" </dev/null
  rc=$?
  assert_eq 2 "$rc" "atk_resolve_device defensively rejects ATK_PROFILE=../evil -> exit 2"
  rm -rf "$tmp_home"
}

# ---------------------------------------------------------------------------
# atk_verify_identity
# ---------------------------------------------------------------------------

test_verify_identity_matching_props_strict() {
  tmp_home=$(atk_test_tmp_home)
  cfg=$(mktemp)
  printf 'EXPECTED_MANUFACTURER=TestCorp\nEXPECTED_MODEL=TestModel\n' >"$cfg"
  rc=$(env -i \
    PATH="$repo_root/tests/shim:/usr/bin:/bin" \
    HOME="$tmp_home" \
    ADB_FIXTURE=one-wireless \
    bash -c ". '$repo_root/bin/lib/common.sh'; atk_parse_config '$cfg' >/dev/null; atk_verify_identity '192.168.1.50:40001' 1 >/dev/null 2>/dev/null; echo \$?")
  assert_eq 0 "$rc" "atk_verify_identity matching props, strict=1 -> rc 0"
  rm -rf "$tmp_home"
  rm -f "$cfg"
}

test_verify_identity_mismatch_strict_exits_4() {
  tmp_home=$(atk_test_tmp_home)
  cfg=$(mktemp)
  printf 'EXPECTED_MODEL=OtherModel\n' >"$cfg"
  rc=$(
    env -i \
      PATH="$repo_root/tests/shim:/usr/bin:/bin" \
      HOME="$tmp_home" \
      ADB_FIXTURE=one-wireless \
      bash -c ". '$repo_root/bin/lib/common.sh'; atk_parse_config '$cfg' >/dev/null; atk_verify_identity '192.168.1.50:40001' 1 >/dev/null 2>/dev/null" </dev/null
    echo $?
  )
  assert_eq 4 "$rc" "atk_verify_identity mismatched model, strict=1 -> exit 4"
  rm -rf "$tmp_home"
  rm -f "$cfg"
}

test_verify_identity_mismatch_nonstrict_warns() {
  tmp_home=$(atk_test_tmp_home)
  cfg=$(mktemp)
  printf 'EXPECTED_MODEL=OtherModel\n' >"$cfg"
  err=$(env -i \
    PATH="$repo_root/tests/shim:/usr/bin:/bin" \
    HOME="$tmp_home" \
    ADB_FIXTURE=one-wireless \
    bash -c ". '$repo_root/bin/lib/common.sh'; atk_parse_config '$cfg' >/dev/null; atk_verify_identity '192.168.1.50:40001' 0 >/dev/null" 2>&1)
  rc=$?
  assert_eq 1 "$rc" "atk_verify_identity mismatched model, strict=0 -> rc 1 (does not exit)"
  assert_contains "$err" "warning: device identity mismatch" "strict=0 mismatch warns on stderr"
  rm -rf "$tmp_home"
  rm -f "$cfg"
}

test_cache_dir_created() {
  tmp_home=$(atk_test_tmp_home)
  dir=$(env -i PATH="/usr/bin:/bin" HOME="$tmp_home" bash -c ". '$repo_root/bin/lib/common.sh'; atk_cache_dir")
  assert_true 0 "atk_cache_dir ran"
  if [ -d "$dir" ]; then
    assert_eq 0 0 "atk_cache_dir created its directory"
  else
    assert_eq 0 1 "atk_cache_dir created its directory"
  fi
  rm -rf "$tmp_home"
}
