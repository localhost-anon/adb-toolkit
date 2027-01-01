# shellcheck shell=bash
# tests/bash/setup.test.sh -- unit tests for setup.sh's non-interactive
# paths (--check, and --install's confirmation gate).
#
# Sourced by tests/bash/run.sh, which has already sourced bin/lib/common.sh
# and defines assert_eq/assert_ne/assert_true/assert_contains, $repo_root,
# and atk_test_tmp_home. Every function here named test_* is discovered and
# run by run.sh (in definition order via `declare -F`).
#
# setup.sh is a standalone CLI script (parses "$@" and exits), so it's
# exercised as a subprocess in an environment-scrubbed sandbox, mirroring
# the `env -i PATH=... bash -c '...'` pattern used throughout
# tests/bash/common.test.sh -- never sourced in-process (it would call
# `exit` and terminate the whole test harness).
#
# shellcheck disable=SC2154 # repo_root is set by tests/bash/run.sh before
# this file is sourced.
# The interactive wizard (stdin is a TTY) is NOT unit-tested here per the
# task brief -- only --check and --install's non-interactive refusal path.

# setup_test_fake_bin_dir -- creates a fresh temp dir containing a fake
# `adb` shell script that responds to `adb version` and exits 0 to
# anything else, echoing the exit code. Returns the dir path.
setup_test_fake_adb_dir() {
  dir=$(mktemp -d)
  cat >"$dir/adb" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  version) echo "Android Debug Bridge version 1.0.41" ;;
  *) : ;;
esac
exit 0
EOF
  chmod +x "$dir/adb"
  printf '%s\n' "$dir"
}

# setup_test_fake_brew_dir <log-file> -- creates a fresh temp dir containing
# a fake `brew` that appends its full argv to <log-file> (one line, space
# separated) and exits 0. Used to assert the package manager is never
# invoked without confirmation.
setup_test_fake_brew_dir() {
  log=$1
  dir=$(mktemp -d)
  cat >"$dir/brew" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$log"
exit 0
EOF
  chmod +x "$dir/brew"
  printf '%s\n' "$dir"
}

# ---------------------------------------------------------------------------
# setup.sh --check
# ---------------------------------------------------------------------------

test_check_exits_0_with_adb_present() {
  fake_dir=$(setup_test_fake_adb_dir)
  tmp_home=$(atk_test_tmp_home)

  out=$(env -i PATH="$fake_dir:/usr/bin:/bin" HOME="$tmp_home" \
    "$repo_root/setup.sh" --check </dev/null 2>&1)
  rc=$?

  assert_eq 0 "$rc" "setup.sh --check with adb on PATH exits 0"
  assert_contains "$out" "1.0.41" "setup.sh --check prints the adb version"

  rm -rf "$fake_dir" "$tmp_home"
}

test_check_exits_9_with_adb_absent() {
  bin_dir=$(mktemp -d)
  tmp_home=$(atk_test_tmp_home)

  out=$(env -i PATH="$bin_dir:/usr/bin:/bin" HOME="$tmp_home" \
    "$repo_root/setup.sh" --check </dev/null 2>&1)
  rc=$?

  assert_eq 9 "$rc" "setup.sh --check with adb absent exits 9"
  assert_contains "$out" "not found on PATH" "setup.sh --check prints install-guide text when adb is absent"
  assert_contains "$out" "platform-tools" "setup.sh --check install guide mentions the platform-tools download"

  rm -rf "$bin_dir" "$tmp_home"
}

test_check_default_mode_matches_explicit_check_when_non_interactive() {
  # No flags at all, but stdin is not a TTY (redirected from /dev/null) --
  # the default wizard must fall back to --check's safe behavior rather
  # than hang or attempt anything interactive.
  bin_dir=$(mktemp -d)
  tmp_home=$(atk_test_tmp_home)

  out=$(env -i PATH="$bin_dir:/usr/bin:/bin" HOME="$tmp_home" \
    "$repo_root/setup.sh" </dev/null 2>&1)
  rc=$?

  assert_eq 9 "$rc" "setup.sh with no flags, non-interactive stdin, adb absent -> exit 9 (never hangs)"

  rm -rf "$bin_dir" "$tmp_home"
}

# ---------------------------------------------------------------------------
# setup.sh --install (confirmation gate)
# ---------------------------------------------------------------------------

test_install_non_interactive_without_yes_exits_8_and_never_invokes_pm() {
  bin_dir=$(mktemp -d) # no adb here -> forces the install path
  brew_log=$(mktemp)
  brew_dir=$(setup_test_fake_brew_dir "$brew_log")
  tmp_home=$(atk_test_tmp_home)

  out=$(env -i PATH="$brew_dir:$bin_dir:/usr/bin:/bin" HOME="$tmp_home" \
    bash -c "echo | '$repo_root/setup.sh' --install" 2>&1)
  rc=$?

  assert_eq 8 "$rc" "setup.sh --install, non-TTY stdin, no --yes -> exit 8"
  assert_contains "$out" "CONFIRMATION_REQUIRED" "install refusal mentions CONFIRMATION_REQUIRED"
  assert_eq "" "$(cat "$brew_log" 2>/dev/null)" "fake brew was never invoked"

  rm -rf "$bin_dir" "$brew_dir" "$tmp_home"
  rm -f "$brew_log"
}

test_install_with_yes_invokes_pm() {
  bin_dir=$(mktemp -d) # no adb here -> forces the install path
  brew_log=$(mktemp)
  brew_dir=$(setup_test_fake_brew_dir "$brew_log")
  tmp_home=$(atk_test_tmp_home)

  # After the fake brew "installs" nothing, adb is still absent, so
  # setup_do_install's final setup_check_adb reports exit 9 -- this test
  # only asserts the package manager WAS invoked once --yes is given.
  env -i PATH="$brew_dir:$bin_dir:/usr/bin:/bin" HOME="$tmp_home" ATK_YES=1 \
    "$repo_root/setup.sh" --install </dev/null >/dev/null 2>&1

  assert_contains "$(cat "$brew_log" 2>/dev/null)" "android-platform-tools" "fake brew was invoked with --yes"

  rm -rf "$bin_dir" "$brew_dir" "$tmp_home"
  rm -f "$brew_log"
}

test_install_already_present_skips_pm() {
  fake_dir=$(setup_test_fake_adb_dir)
  brew_log=$(mktemp)
  brew_dir=$(setup_test_fake_brew_dir "$brew_log")
  tmp_home=$(atk_test_tmp_home)

  out=$(env -i PATH="$fake_dir:$brew_dir:/usr/bin:/bin" HOME="$tmp_home" \
    "$repo_root/setup.sh" --install </dev/null 2>&1)
  rc=$?

  assert_eq 0 "$rc" "setup.sh --install with adb already present exits 0"
  assert_eq "" "$(cat "$brew_log" 2>/dev/null)" "fake brew is not invoked when adb is already present"

  rm -rf "$fake_dir" "$brew_dir" "$tmp_home"
  rm -f "$brew_log"
}

# ---------------------------------------------------------------------------
# usage / misc
# ---------------------------------------------------------------------------

test_check_and_install_together_is_usage_error() {
  tmp_home=$(atk_test_tmp_home)
  out=$(env -i PATH="/usr/bin:/bin" HOME="$tmp_home" \
    "$repo_root/setup.sh" --check --install </dev/null 2>&1)
  rc=$?
  assert_eq 2 "$rc" "setup.sh --check --install together is a usage error"
  rm -rf "$tmp_home"
}

test_help_exits_0() {
  tmp_home=$(atk_test_tmp_home)
  out=$(env -i PATH="/usr/bin:/bin" HOME="$tmp_home" \
    "$repo_root/setup.sh" --help </dev/null 2>&1)
  rc=$?
  assert_eq 0 "$rc" "setup.sh --help exits 0"
  assert_contains "$out" "usage: setup.sh" "setup.sh --help prints usage"
  rm -rf "$tmp_home"
}
