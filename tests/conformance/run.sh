#!/usr/bin/env bash
# tests/conformance/run.sh — language-agnostic conformance runner (bash side).
#
# Usage: tests/conformance/run.sh <bin-dir>
#   <bin-dir> is prepended to PATH (ahead of the fake-adb shim) so real tool
#   binaries in that directory (e.g. bin/ for Task 2+) are exercised. The
#   shim directory (tests/shim) is placed on PATH right after <bin-dir>, so
#   any invocation of `adb` resolves to tests/shim/adb unless <bin-dir>
#   itself provides one (this is how Task 0 self-tests: run.sh tests/shim
#   runs the smoke case's ["adb", ...] command directly against the shim).
#
# CONFORMANCE CASE SCHEMA (binding contract for Tasks 1-4; keep run.ps1 in
# sync). Each cases/*.json file is either a single case object or a JSON
# array of case objects:
#   {
#     "name": "<string, required, unique across the run>",
#     "adb_fixture": "<string, required — fixture basename, sets ADB_FIXTURE>",
#     "env": { "KEY": "value", ... },            // optional, extra env vars
#     "stdin": "<string>",                        // optional, piped to stdin;
#                                                   // if absent, stdin is /dev/null
#     "command": ["argv0", "arg1", ...],          // required, argv to execute
#     "expected_exit_code": 0,                    // required, integer
#     "expected_stdout_json_subset": { ... },     // optional; every key in
#                                                   // this object must exist
#                                                   // in the actual stdout's
#                                                   // parsed JSON with an
#                                                   // equal value (deep
#                                                   // compare for nested
#                                                   // objects); extra keys
#                                                   // in actual stdout are
#                                                   // ignored/allowed.
#     "expected_stdout_regex": "<extended-regex>",// optional, grep -E match
#                                                   // against raw stdout
#     "expect_no_stdout_ansi": true,               // optional; when true,
#                                                   // stdout must contain no
#                                                   // ESC (0x1b) byte
#     "pre_files": ["path", {"path":"p","content":"c"}] // optional (Task 2+);
#                                                   // each entry is either a
#                                                   // plain path string (an
#                                                   // empty file is created)
#                                                   // or {"path":...,
#                                                   // "content":...}. Every
#                                                   // path is relative to a
#                                                   // fresh per-case cwd that
#                                                   // the command is run
#                                                   // from (parent dirs are
#                                                   // created as needed).
#     "expected_output_file": {                    // optional; asserts a
#       "path": "out.png",                          // file the command is
#       "min_bytes": 1                              // expected to write.
#     },                                            // "path" is relative to
#                                                   // the per-case cwd
#                                                   // (required); "min_bytes"
#                                                   // defaults to 0. Fails if
#                                                   // the file does not exist
#                                                   // or its size in bytes is
#                                                   // less than min_bytes.
#   }
# A case fails if ANY provided expectation does not hold. `run.sh <bin-dir>`
# executes every case found under cases/*.json, prints PASS/FAIL per case,
# and exits 0 only if every case passed.
#
# DEV-ONLY DEPENDENCY: this runner requires `jq` (JSON parsing + the
# stdout-json-subset check). Not a runtime dependency of the toolkit itself
# — see CONTRIBUTING. run.ps1 uses PowerShell's native ConvertFrom-Json
# instead and has no such external dependency.
#
# bash 3.2 COMPATIBILITY REQUIRED (see tests/shim/adb header comment).

set -u

if ! command -v jq >/dev/null 2>&1; then
  echo "error: jq is required to run the conformance suite (dev-only dependency)" >&2
  exit 1
fi

cases_dir_override=""
bin_dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --cases-dir)
      if [ "$#" -lt 2 ]; then
        echo "error: --cases-dir requires an argument" >&2
        exit 2
      fi
      cases_dir_override=$2
      shift 2
      ;;
    --cases-dir=*)
      cases_dir_override=${1#--cases-dir=}
      shift
      ;;
    *)
      if [ -z "$bin_dir" ]; then
        bin_dir=$1
      fi
      shift
      ;;
  esac
done

if [ -z "$bin_dir" ]; then
  echo "usage: $0 [--cases-dir <dir>] <bin-dir>" >&2
  exit 2
fi

# Canonicalize bin_dir to an absolute path *before* any per-case cd. Cases
# run in a fresh per-case cwd (see below); if bin_dir were left as a
# relative string (e.g. "bin"), it would be prepended to PATH verbatim and
# would no longer resolve once the cwd changes, causing every tool
# invocation to fail with "command not found".
bin_dir_orig=$bin_dir
if ! bin_dir=$(cd "$bin_dir" 2>/dev/null && pwd); then
  echo "error: bin-dir '$bin_dir_orig' is not a directory" >&2
  exit 2
fi

self_dir=$(cd "$(dirname "$0")" && pwd)
shim_dir="$self_dir/../shim"
if [ -n "$cases_dir_override" ]; then
  if ! cases_dir=$(cd "$cases_dir_override" 2>/dev/null && pwd); then
    echo "error: --cases-dir '$cases_dir_override' is not a directory" >&2
    exit 2
  fi
else
  cases_dir="$self_dir/cases"
fi
work_dir=$(mktemp -d 2>/dev/null || mktemp -d -t atkconf)

total=0
failed=0

# Space-separated names of env vars exported for the *previous* case's
# `env` block. Before applying a new case's env, every name recorded here
# is unset first, so a case never silently inherits an earlier case's env
# vars (only PATH/ADB_FIXTURE/ADB_SHIM_LOG persist across cases, and those
# are always explicitly reset per case below).
prev_case_env_keys=""

# is_json_subset <expected-json-file> <actual-json-text>
# Deep-subset check: every key/value in expected must exist and match in
# actual (nested objects compared recursively); extra keys in actual are OK.
is_json_subset() {
  exp_file=$1
  act_text=$2
  printf '%s' "$act_text" | jq -e --slurpfile exp "$exp_file" '
    def is_subset($e; $a):
      if ($e|type) == "object" then
        ($e|keys_unsorted) as $ks
        | reduce $ks[] as $k (true;
            . and ($a|type) == "object" and ($a|has($k)) and is_subset($e[$k]; $a[$k]))
      else
        $e == $a
      end;
    is_subset($exp[0]; .)
  ' >/dev/null 2>&1
}

for case_file in "$cases_dir"/*.json; do
  [ -e "$case_file" ] || continue
  n=$(jq 'if type=="array" then length else 1 end' "$case_file")
  i=0
  while [ "$i" -lt "$n" ]; do
    if [ "$(jq 'type=="array"' "$case_file")" = "true" ]; then
      case_json=$(jq -c ".[$i]" "$case_file")
    else
      case_json=$(cat "$case_file")
    fi

    name=$(printf '%s' "$case_json" | jq -r '.name')
    fixture=$(printf '%s' "$case_json" | jq -r '.adb_fixture')
    exp_exit=$(printf '%s' "$case_json" | jq -r '.expected_exit_code')
    stdin_val=$(printf '%s' "$case_json" | jq -r 'if has("stdin") then .stdin else "" end')
    has_stdin=$(printf '%s' "$case_json" | jq -r 'has("stdin")')

    total=$((total + 1))

    # Build argv from .command
    argv_file="$work_dir/argv.$total"
    printf '%s' "$case_json" | jq -r '.command[]' >"$argv_file"
    set --
    while IFS= read -r a; do
      set -- "$@" "$a"
    done <"$argv_file"

    # Extra env from .env
    env_file="$work_dir/env.$total"
    printf '%s' "$case_json" | jq -r '(.env // {}) | to_entries[] | "\(.key)=\(.value)"' >"$env_file"

    log_file="$work_dir/log.$total"
    : >"$log_file"

    # Fresh per-case cwd; populate any requested pre_files before running.
    case_cwd="$work_dir/cwd.$total"
    mkdir -p "$case_cwd"
    pre_files_file="$work_dir/prefiles.$total"
    printf '%s' "$case_json" | jq -c '
      (.pre_files // []) | map(if type == "string" then {path: ., content: ""} else . end)[]
    ' >"$pre_files_file"
    while IFS= read -r pf_json; do
      [ -z "$pf_json" ] && continue
      pf_path=$(printf '%s' "$pf_json" | jq -r '.path')
      pf_content=$(printf '%s' "$pf_json" | jq -r '.content // ""')
      pf_full="$case_cwd/$pf_path"
      mkdir -p "$(dirname "$pf_full")"
      printf '%s' "$pf_content" >"$pf_full"
    done <"$pre_files_file"

    old_path=$PATH
    PATH="$bin_dir:$shim_dir:$PATH"
    export PATH
    ADB_FIXTURE=$fixture
    ADB_SHIM_LOG=$log_file
    export ADB_FIXTURE ADB_SHIM_LOG

    # Isolate atk_cache_dir()/atk_config_dir() (which key off $HOME and the
    # XDG_*_HOME vars) to a fresh per-case directory. Without this, a real
    # cached device endpoint written by one case's atk_resolve_device call
    # would leak into and pollute a later case in the same suite run.
    home_dir="$case_cwd/.home"
    mkdir -p "$home_dir"
    HOME=$home_dir
    XDG_CACHE_HOME="$home_dir/.cache"
    XDG_CONFIG_HOME="$home_dir/.config"
    export HOME XDG_CACHE_HOME XDG_CONFIG_HOME

    # Unset every env var exported for the previous case before applying
    # this case's env, so cases never leak env vars into one another.
    for k in $prev_case_env_keys; do
      unset "$k"
    done
    prev_case_env_keys=""
    while IFS='=' read -r k v; do
      [ -z "$k" ] && continue
      export "$k=$v"
      prev_case_env_keys="$prev_case_env_keys $k"
    done <"$env_file"

    if [ "$has_stdin" = "true" ]; then
      actual_stdout=$(cd "$case_cwd" && printf '%s' "$stdin_val" | "$@" 2>"$work_dir/stderr.$total")
    else
      actual_stdout=$(cd "$case_cwd" && "$@" </dev/null 2>"$work_dir/stderr.$total")
    fi
    actual_exit=$?

    PATH=$old_path
    export PATH

    ok=1
    reasons=""

    if [ "$actual_exit" != "$exp_exit" ]; then
      ok=0
      reasons="$reasons exit_code(expected=$exp_exit,actual=$actual_exit)"
    fi

    has_regex=$(printf '%s' "$case_json" | jq -r 'has("expected_stdout_regex")')
    if [ "$has_regex" = "true" ]; then
      regex=$(printf '%s' "$case_json" | jq -r '.expected_stdout_regex')
      if ! printf '%s' "$actual_stdout" | grep -Eq -- "$regex"; then
        ok=0
        reasons="$reasons stdout_regex_mismatch(/$regex/)"
      fi
    fi

    has_subset=$(printf '%s' "$case_json" | jq -r 'has("expected_stdout_json_subset")')
    if [ "$has_subset" = "true" ]; then
      subset_file="$work_dir/subset.$total"
      printf '%s' "$case_json" | jq -c '.expected_stdout_json_subset' >"$subset_file"
      if ! is_json_subset "$subset_file" "$actual_stdout"; then
        ok=0
        reasons="$reasons stdout_json_subset_mismatch"
      fi
    fi

    no_ansi=$(printf '%s' "$case_json" | jq -r 'if has("expect_no_stdout_ansi") then .expect_no_stdout_ansi else false end')
    if [ "$no_ansi" = "true" ]; then
      if printf '%s' "$actual_stdout" | grep -q "$(printf '\033')"; then
        ok=0
        reasons="$reasons stdout_contains_ansi"
      fi
    fi

    has_out_file=$(printf '%s' "$case_json" | jq -r 'has("expected_output_file")')
    if [ "$has_out_file" = "true" ]; then
      out_file_path=$(printf '%s' "$case_json" | jq -r '.expected_output_file.path')
      out_file_min_bytes=$(printf '%s' "$case_json" | jq -r '(.expected_output_file.min_bytes // 0)')
      out_file_full="$case_cwd/$out_file_path"
      if [ ! -e "$out_file_full" ]; then
        ok=0
        reasons="$reasons output_file_missing($out_file_path)"
      else
        out_file_size=$(wc -c <"$out_file_full" | tr -d ' ')
        if [ "$out_file_size" -lt "$out_file_min_bytes" ]; then
          ok=0
          reasons="$reasons output_file_too_small(expected>=$out_file_min_bytes,actual=$out_file_size)"
        fi
      fi
    fi

    has_log_contains=$(printf '%s' "$case_json" | jq -r 'has("expected_shim_log_contains")')
    if [ "$has_log_contains" = "true" ]; then
      n_lc=$(printf '%s' "$case_json" | jq -r '.expected_shim_log_contains | length')
      j_lc=0
      while [ "$j_lc" -lt "$n_lc" ]; do
        needle=$(printf '%s' "$case_json" | jq -r ".expected_shim_log_contains[$j_lc]")
        if ! grep -qF -- "$needle" "$log_file" 2>/dev/null; then
          ok=0
          reasons="$reasons shim_log_missing($needle)"
        fi
        j_lc=$((j_lc + 1))
      done
    fi

    has_log_not_contains=$(printf '%s' "$case_json" | jq -r 'has("expected_shim_log_not_contains")')
    if [ "$has_log_not_contains" = "true" ]; then
      n_lnc=$(printf '%s' "$case_json" | jq -r '.expected_shim_log_not_contains | length')
      j_lnc=0
      while [ "$j_lnc" -lt "$n_lnc" ]; do
        needle=$(printf '%s' "$case_json" | jq -r ".expected_shim_log_not_contains[$j_lnc]")
        if grep -qF -- "$needle" "$log_file" 2>/dev/null; then
          ok=0
          reasons="$reasons shim_log_unexpected($needle)"
        fi
        j_lnc=$((j_lnc + 1))
      done
    fi

    if [ "$ok" = "1" ]; then
      echo "PASS $name"
    else
      failed=$((failed + 1))
      echo "FAIL $name -$reasons"
      echo "  stdout: $actual_stdout" | head -5
      echo "  stderr: $(cat "$work_dir/stderr.$total" 2>/dev/null)"
    fi

    i=$((i + 1))
  done
done

rm -rf "$work_dir"

echo "----"
echo "$total case(s), $failed failed"
if [ "$failed" -ne 0 ]; then
  exit 1
fi
exit 0
