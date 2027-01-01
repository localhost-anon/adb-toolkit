#!/usr/bin/env bash
# bin/lib/common.sh — shared bash library for every adb-toolkit tool.
#
# Meant to be `source`d (never executed) by bin/adb-* and debloat/debloat.sh.
#
# Implements the "Core contracts" section of
# docs/superpowers/specs/2026-07-19-adb-toolkit-design.md: config parsing
# that is never sourced/eval'd, device resolution + identity verification,
# JSON output, shared exit codes, common-flag parsing, and confirmation
# prompts.
#
# Exit codes (shared, documented in the spec): 0 ok · 2 usage/config ·
# 3 device not found · 4 identity mismatch · 5 adb failure ·
# 6 partial success · 7 user cancelled · 8 confirmation required ·
# 9 unsupported device · 10 timeout · 11 local fs failure.
#
# bash 3.2 COMPATIBILITY REQUIRED (macOS system bash is 3.2 -- see
# tests/shim/adb header comment). This binds every bash file in the repo:
# no associative arrays, no mapfile/readarray, no ${var^^}/${var,,}.

set -u

# ---------------------------------------------------------------------------
# Location bookkeeping
# ---------------------------------------------------------------------------

# ADB -- the adb binary to invoke. Overridable (tests point PATH at
# tests/shim/adb; real installs just use whatever `adb` resolves to on PATH).
: "${ADB:=adb}"

# ATK_LIB_DIR / ATK_ROOT are computed once at source time from this file's
# own location (bin/lib/common.sh), independent of the caller's $0.
ATK_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ATK_ROOT=$(cd "$ATK_LIB_DIR/../.." && pwd)

# atk_root -- absolute path to the repo root containing this common.sh.
atk_root() {
  printf '%s\n' "$ATK_ROOT"
}

# atk_os -- normalized OS name: "darwin", "linux", or a lowercased fallback.
atk_os() {
  uname_s=$(uname -s 2>/dev/null || echo unknown)
  case "$uname_s" in
    Darwin) echo darwin ;;
    Linux) echo linux ;;
    *) printf '%s\n' "$uname_s" | tr '[:upper:]' '[:lower:]' ;;
  esac
}

# ---------------------------------------------------------------------------
# Config / cache directories
# ---------------------------------------------------------------------------

# atk_config_dir -- OS user config dir for adb-toolkit. Does not create it.
atk_config_dir() {
  case "$(atk_os)" in
    darwin) printf '%s\n' "$HOME/Library/Application Support/adb-toolkit" ;;
    *) printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/adb-toolkit" ;;
  esac
}

# atk_cache_dir -- OS user cache dir for adb-toolkit. Creates it (mkdir -p).
atk_cache_dir() {
  case "$(atk_os)" in
    darwin) dir="$HOME/Library/Caches/adb-toolkit" ;;
    *) dir="${XDG_CACHE_HOME:-$HOME/.cache}/adb-toolkit" ;;
  esac
  mkdir -p "$dir" 2>/dev/null || true
  printf '%s\n' "$dir"
}

# atk_find_config [explicit-path] -- echoes the config file path per the
# spec's lookup order:
#   1. explicit-path (--config), echoed as-is.
#   2. $ADB_TOOLKIT_CONF, echoed as-is.
#   3. atk_config_dir()/device.conf, only if it exists.
#   4. repo-root device.conf, only when running from a source checkout
#      (atk_root()/.git is a directory).
# Returns 1 (no output) if nothing matches.
atk_find_config() {
  explicit=${1:-}
  if [ -n "$explicit" ]; then
    printf '%s\n' "$explicit"
    return 0
  fi
  if [ -n "${ADB_TOOLKIT_CONF:-}" ]; then
    printf '%s\n' "$ADB_TOOLKIT_CONF"
    return 0
  fi
  cfg_dir_file="$(atk_config_dir)/device.conf"
  if [ -f "$cfg_dir_file" ]; then
    printf '%s\n' "$cfg_dir_file"
    return 0
  fi
  root_file="$(atk_root)/device.conf"
  if [ -f "$root_file" ] && [ -d "$(atk_root)/.git" ]; then
    printf '%s\n' "$root_file"
    return 0
  fi
  return 1
}

# ---------------------------------------------------------------------------
# atk_parse_config <file>
# ---------------------------------------------------------------------------
#
# Strict line-oriented parser for the untrusted device.conf file. NEVER
# `source`s or `eval`s the file. Allowlisted keys only; unknown/duplicate
# keys, control characters, command-substitution syntax ($( ) or
# backticks), and malformed lines all return 2 with a message on stderr.
# Trailing CRLF is stripped and accepted. Blank lines and comment lines
# (starting with #) are skipped.
#
# On success (rc 0) sets: CFG_DEVICE_GUID CFG_DEVICE_SERIAL CFG_MODEL_TAG
# CFG_EXPECTED_MANUFACTURER CFG_EXPECTED_MODEL
# CFG_EXPECTED_FINGERPRINT_PREFIX (each defaults to "" if not present).
atk_parse_config() {
  file=${1:-}
  if [ -z "$file" ] || [ ! -f "$file" ]; then
    echo "error: config file not found: $file" >&2
    return 2
  fi

  CFG_DEVICE_GUID=""
  CFG_DEVICE_SERIAL=""
  CFG_MODEL_TAG=""
  CFG_EXPECTED_MANUFACTURER=""
  CFG_EXPECTED_MODEL=""
  CFG_EXPECTED_FINGERPRINT_PREFIX=""

  seen_keys=""
  lineno=0

  while IFS= read -r rawline || [ -n "$rawline" ]; do
    lineno=$((lineno + 1))
    # Strip a single trailing CR (CRLF line endings are accepted).
    line="${rawline%$'\r'}"

    case "$line" in
      '' | '#'*)
        continue
        ;;
    esac

    # shellcheck disable=SC2016 # intentional literal glob, not expansion
    case "$line" in
      *'$('* | *'`'*)
        echo "error: $file:$lineno: command substitution syntax not allowed" >&2
        return 2
        ;;
    esac

    if printf '%s' "$line" | LC_ALL=C grep -q '[[:cntrl:]]'; then
      echo "error: $file:$lineno: control character in line" >&2
      return 2
    fi

    case "$line" in
      *=*) ;;
      *)
        echo "error: $file:$lineno: malformed line (expected KEY=VALUE): $line" >&2
        return 2
        ;;
    esac

    key="${line%%=*}"
    value="${line#*=}"

    if [ -z "$key" ]; then
      echo "error: $file:$lineno: malformed line (empty key): $line" >&2
      return 2
    fi

    case "$key" in
      DEVICE_GUID | DEVICE_SERIAL | MODEL_TAG | EXPECTED_MANUFACTURER | EXPECTED_MODEL | EXPECTED_FINGERPRINT_PREFIX)
        ;;
      *)
        echo "error: $file:$lineno: unknown config key: $key" >&2
        return 2
        ;;
    esac

    case " $seen_keys " in
      *" $key "*)
        echo "error: $file:$lineno: duplicate config key: $key" >&2
        return 2
        ;;
    esac
    seen_keys="$seen_keys $key"

    case "$value" in
      *[!A-Za-z0-9._:/-]* | "")
        echo "error: $file:$lineno: malformed value for $key (allowed: A-Za-z0-9._:/-, non-empty): $value" >&2
        return 2
        ;;
    esac

    # shellcheck disable=SC2034 # these are the function's documented output
    # contract: consumed by callers (other tools) after sourcing this lib,
    # not used within common.sh itself beyond MODEL_TAG (reserved for
    # future display use).
    case "$key" in
      DEVICE_GUID) CFG_DEVICE_GUID="$value" ;;
      DEVICE_SERIAL) CFG_DEVICE_SERIAL="$value" ;;
      MODEL_TAG) CFG_MODEL_TAG="$value" ;;
      EXPECTED_MANUFACTURER) CFG_EXPECTED_MANUFACTURER="$value" ;;
      EXPECTED_MODEL) CFG_EXPECTED_MODEL="$value" ;;
      EXPECTED_FINGERPRINT_PREFIX) CFG_EXPECTED_FINGERPRINT_PREFIX="$value" ;;
    esac
  done <"$file"

  return 0
}

# ---------------------------------------------------------------------------
# JSON helpers
# ---------------------------------------------------------------------------

# atk_json_escape <string> -- echoes <string> with backslashes, double
# quotes, tabs, and embedded newlines escaped for inclusion inside a JSON
# string literal (caller supplies the surrounding quotes). Portable across
# BSD and GNU sed/awk (uses awk for the multiline-join step rather than a
# GNU-sed-only N;ba idiom).
atk_json_escape() {
  s=${1:-}
  printf '%s' "$s" \
    | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e "s/$(printf '\t')/\\\\t/g" \
    | awk '{ if (NR > 1) printf "\\n"; printf "%s", $0 }'
}

# atk_emit_json <command> <ok:true|false> [result-json-fragment]
#
# Prints exactly one JSON document on stdout:
#   {"schema_version":"1.0","ok":<ok>,"command":"<command>"[,<fragment>]}
# <result-json-fragment>, if given, must be pre-formatted raw JSON text for
# additional top-level `"key":value` members (no surrounding braces).
atk_emit_json() {
  cmd=${1:-}
  ok=${2:-true}
  frag=${3:-}
  esc_cmd=$(atk_json_escape "$cmd")
  if [ -n "$frag" ]; then
    printf '{"schema_version":"1.0","ok":%s,"command":"%s",%s}\n' "$ok" "$esc_cmd" "$frag"
  else
    printf '{"schema_version":"1.0","ok":%s,"command":"%s"}\n' "$ok" "$esc_cmd"
  fi
}

# atk_die <exit-code> <ERROR_CODE> <message...>
#
# Reports the error (JSON error object on stdout when ATK_JSON=1, else
# "error: <ERROR_CODE>: message" on stderr) and ALWAYS exits with
# <exit-code>. Never returns. The plain-text form embeds the machine
# error code so callers/tests can grep for it even outside --json mode.
atk_die() {
  code=$1
  errcode=$2
  shift 2
  msg="$*"
  if [ "${ATK_JSON:-0}" = "1" ]; then
    esc_code=$(atk_json_escape "$errcode")
    esc_msg=$(atk_json_escape "$msg")
    printf '{"schema_version":"1.0","ok":false,"error":{"code":"%s","message":"%s","retryable":false,"suggested_actions":[]}}\n' \
      "$esc_code" "$esc_msg"
  else
    echo "error: $errcode: $msg" >&2
  fi
  exit "$code"
}

# ---------------------------------------------------------------------------
# Input validation
# ---------------------------------------------------------------------------

# atk_valid_package <name> -- returns 0 if <name> matches the Android
# package-name pattern (^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$: at least two
# dot-separated segments, each [A-Za-z0-9_]+), else returns 1.
atk_valid_package() {
  name=${1:-}
  case "$name" in
    *[!A-Za-z0-9_.]*)
      return 1
      ;;
  esac
  case "$name" in
    *.*) ;;
    *) return 1 ;;
  esac
  case "$name" in
    .* | *. | *..*)
      return 1
      ;;
  esac
  return 0
}

# atk_valid_profile <name> -- returns 0 if <name> matches ^[A-Za-z0-9_-]+$
# (profile names are spliced unvalidated into config/cache file paths, so
# this guards against path traversal e.g. "../evil" or "a/b"), else
# returns 1. Implemented with a `case` glob (no [[ =~ ]], bash 3.2).
atk_valid_profile() {
  name=${1:-}
  [ -n "$name" ] || return 1
  case "$name" in
    *[!A-Za-z0-9_-]*)
      return 1
      ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# Common CLI flags
# ---------------------------------------------------------------------------

# atk_common_flags <argv...> -- parses shared flags (--help --version
# --profile X --serial X --config X --json --quiet --verbose --no-color
# --timeout N --yes --dry-run --force) into ATK_* globals, leaving
# everything else in the ATK_ARGS array (bash 3.2 plain array).
#
# Sets: ATK_HELP ATK_VERSION ATK_JSON ATK_QUIET ATK_VERBOSE ATK_NO_COLOR
#       ATK_YES ATK_DRY_RUN ATK_FORCE   (each "0" or "1")
#       ATK_PROFILE ATK_SERIAL ATK_CONFIG ATK_TIMEOUT   (each "" or value)
#       ATK_ARGS  (array of leftover, tool-specific arguments)
atk_common_flags() {
  ATK_HELP=0
  ATK_VERSION=0
  ATK_JSON=${ATK_JSON:-0}
  ATK_QUIET=0
  ATK_VERBOSE=0
  ATK_NO_COLOR=0
  ATK_YES=${ATK_YES:-0}
  ATK_DRY_RUN=0
  ATK_FORCE=0
  ATK_PROFILE=""
  ATK_SERIAL=""
  ATK_CONFIG=""
  ATK_TIMEOUT=""
  ATK_ARGS=()

  # shellcheck disable=SC2034 # ATK_HELP/VERSION/QUIET/VERBOSE/NO_COLOR/
  # TIMEOUT/DRY_RUN/FORCE are this function's documented output contract,
  # read by calling tools after atk_common_flags returns -- not used
  # within common.sh itself.
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --help) ATK_HELP=1 ; shift ;;
      --version) ATK_VERSION=1 ; shift ;;
      --profile)
        ATK_PROFILE=${2:-}
        if ! atk_valid_profile "$ATK_PROFILE"; then
          atk_die 2 INVALID_PROFILE "invalid profile name: $ATK_PROFILE"
        fi
        shift 2
        ;;
      --serial) ATK_SERIAL=${2:-} ; shift 2 ;;
      --config) ATK_CONFIG=${2:-} ; shift 2 ;;
      --json) ATK_JSON=1 ; shift ;;
      --quiet) ATK_QUIET=1 ; shift ;;
      --verbose) ATK_VERBOSE=1 ; shift ;;
      --no-color) ATK_NO_COLOR=1 ; shift ;;
      --timeout) ATK_TIMEOUT=${2:-} ; shift 2 ;;
      --yes) ATK_YES=1 ; shift ;;
      --dry-run) ATK_DRY_RUN=1 ; shift ;;
      --force) ATK_FORCE=1 ; shift ;;
      *) ATK_ARGS+=("$1") ; shift ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# Confirmation
# ---------------------------------------------------------------------------

# atk_confirm <prompt> -- interactive confirmation gate for mutating
# commands.
#   - ATK_YES=1 (--yes passed): auto-confirms, returns 0, no prompt.
#   - stdin is a TTY: prints "<prompt> [y/N] " to stderr, reads an answer;
#     y/yes (case-insensitive) -> returns 0; else atk_die 7 USER_CANCELLED.
#   - stdin is NOT a TTY (and ATK_YES != 1): never blocks -- atk_die 8
#     CONFIRMATION_REQUIRED.
atk_confirm() {
  prompt=${1:-Proceed?}
  if [ "${ATK_YES:-0}" = "1" ]; then
    return 0
  fi
  if [ -t 0 ]; then
    printf '%s [y/N] ' "$prompt" >&2
    read -r answer
    case "$answer" in
      y | Y | yes | YES | Yes)
        return 0
        ;;
      *)
        atk_die 7 USER_CANCELLED "confirmation declined: $prompt"
        ;;
    esac
  else
    atk_die 8 CONFIRMATION_REQUIRED "non-interactive stdin: refusing to prompt (pass --yes): $prompt"
  fi
}

# ---------------------------------------------------------------------------
# Identity verification
# ---------------------------------------------------------------------------

# atk_verify_identity <serial-or-endpoint> <strict:0|1>
#
# Compares live `getprop` manufacturer/model/fingerprint against
# CFG_EXPECTED_MANUFACTURER / CFG_EXPECTED_MODEL /
# CFG_EXPECTED_FINGERPRINT_PREFIX (set by a prior atk_parse_config call).
# Unset/empty CFG_EXPECTED_* values are skipped silently.
#   - No configured expectations -> returns 0 trivially.
#   - All configured expectations match -> returns 0.
#   - Mismatch, strict=1 -> atk_die 4 IDENTITY_MISMATCH.
#   - Mismatch, strict=0 -> warns on stderr, returns 1 (does not exit).
atk_verify_identity() {
  target=${1:-}
  strict=${2:-0}

  mismatch=0
  detail=""

  if [ -n "${CFG_EXPECTED_MANUFACTURER:-}" ]; then
    actual=$("$ADB" -s "$target" shell getprop ro.product.manufacturer 2>/dev/null | tr -d '\r')
    if [ "$actual" != "$CFG_EXPECTED_MANUFACTURER" ]; then
      mismatch=1
      detail="$detail manufacturer(expected=$CFG_EXPECTED_MANUFACTURER,actual=$actual)"
    fi
  fi

  if [ -n "${CFG_EXPECTED_MODEL:-}" ]; then
    actual=$("$ADB" -s "$target" shell getprop ro.product.model 2>/dev/null | tr -d '\r')
    if [ "$actual" != "$CFG_EXPECTED_MODEL" ]; then
      mismatch=1
      detail="$detail model(expected=$CFG_EXPECTED_MODEL,actual=$actual)"
    fi
  fi

  if [ -n "${CFG_EXPECTED_FINGERPRINT_PREFIX:-}" ]; then
    actual=$("$ADB" -s "$target" shell getprop ro.build.fingerprint 2>/dev/null | tr -d '\r')
    case "$actual" in
      "$CFG_EXPECTED_FINGERPRINT_PREFIX"*) ;;
      *)
        mismatch=1
        detail="$detail fingerprint(expected_prefix=$CFG_EXPECTED_FINGERPRINT_PREFIX,actual=$actual)"
        ;;
    esac
  fi

  if [ "$mismatch" = "1" ]; then
    if [ "$strict" = "1" ]; then
      atk_die 4 IDENTITY_MISMATCH "device identity mismatch:$detail"
    fi
    echo "warning: device identity mismatch:$detail" >&2
    return 1
  fi

  return 0
}

# ---------------------------------------------------------------------------
# Device resolution
# ---------------------------------------------------------------------------

# atk_resolve_device -- resolves a target serial/endpoint per the spec's
# precedence and echoes it to stdout on success (rc 0):
#   1. $ATK_SERIAL (explicit --serial; set via atk_common_flags)
#   2. $ANDROID_SERIAL
#   3. $ATK_PROFILE -> $(atk_config_dir)/devices/<profile>.conf ->
#      CFG_DEVICE_SERIAL (fallback CFG_DEVICE_GUID)
#   4. $ATK_CONFIG, or the file atk_find_config would pick -> same
#      CFG_DEVICE_SERIAL/CFG_DEVICE_GUID fallback
#   5. exactly one connected device (`adb devices -l`, state "device")
#   6. mDNS discovery (`adb mdns services`), filtered to CFG_DEVICE_GUID
#      when known, else the first _adb-tls-connect._tcp service; connects
#   7. cached endpoint, re-verified via atk_verify_identity (non-strict)
#      before being trusted -- never used without re-verification.
#
# On success, caches the resolved value to
# $(atk_cache_dir)/<profile-or-'default'>.endpoint as
# "endpoint<TAB>identity-hash".
#
# Exits 3 (DEVICE_NOT_FOUND) via atk_die if nothing resolves.
atk_load_config() {
  # Loads the selected profile, or else the selected config, into CFG_*.
  # Fails closed (exit 2): a selected file that is missing or malformed must
  # never lead to discovery of some other device. No config at all is fine.
  # Call it in the parent shell when CFG_* must survive $(atk_resolve_device).
  if [ -n "${ATK_PROFILE:-}" ]; then
    atk_valid_profile "$ATK_PROFILE" || atk_die 2 INVALID_PROFILE "invalid profile name: $ATK_PROFILE"
    sel_file="$(atk_config_dir)/devices/$ATK_PROFILE.conf"
  else
    sel_file=$(atk_find_config "${ATK_CONFIG:-}" 2>/dev/null || true)
  fi
  [ -z "$sel_file" ] && return 0
  atk_parse_config "$sel_file" || atk_die 2 INVALID_CONFIG "cannot use config file: $sel_file"
}

atk_resolve_device() {
  serial=""
  profile=${ATK_PROFILE:-}

  # Defensive re-validation: profile is spliced unvalidated into config/
  # cache file paths below, so even though atk_common_flags already rejects
  # bad --profile values at parse time, guard here too in case a caller
  # sets ATK_PROFILE directly.
  if [ -n "$profile" ] && ! atk_valid_profile "$profile"; then
    atk_die 2 INVALID_PROFILE "invalid profile name: $profile"
  fi

  if [ -n "${ATK_SERIAL:-}" ]; then
    serial="$ATK_SERIAL"
  elif [ -n "${ANDROID_SERIAL:-}" ]; then
    serial="$ANDROID_SERIAL"
  else
    atk_load_config
    if [ -n "$sel_file" ]; then
      serial=${CFG_DEVICE_SERIAL:-}
      [ -z "$serial" ] && serial=${CFG_DEVICE_GUID:-}
    fi
  fi

  if [ -z "$serial" ]; then
    devices_out=$("$ADB" devices -l 2>/dev/null)
    dev_lines=$(printf '%s\n' "$devices_out" | awk '$2=="device"{print}')
    dev_count=$(printf '%s\n' "$dev_lines" | grep -c .)
    if [ "$dev_count" -eq 1 ] 2>/dev/null; then
      serial=$(printf '%s\n' "$dev_lines" | awk '{print $1; exit}')
    elif [ "$dev_count" -gt 1 ] 2>/dev/null && [ -z "${CFG_DEVICE_GUID:-}" ]; then
      atk_die 3 AMBIGUOUS_DEVICE "$dev_count devices are connected; choose one with --serial or --profile"
    fi
  fi

  if [ -z "$serial" ]; then
    mdns_out=$("$ADB" mdns services 2>/dev/null)
    guid=${CFG_DEVICE_GUID:-}
    if [ -n "$guid" ]; then
      candidate=$(printf '%s\n' "$mdns_out" | awk -v g="$guid" '$1==g && $2=="_adb-tls-connect._tcp"{print $3; exit}')
    else
      candidate=$(printf '%s\n' "$mdns_out" | awk '$2=="_adb-tls-connect._tcp"{print $3}' | sort -u)
      if [ "$(printf '%s\n' "$candidate" | grep -c .)" -gt 1 ]; then
        atk_die 3 AMBIGUOUS_DEVICE "more than one wireless device found; choose one with --serial or --profile"
      fi
    fi
    if [ -n "$candidate" ]; then
      "$ADB" connect "$candidate" >/dev/null 2>&1
      if atk_verify_identity "$candidate" 0 >/dev/null 2>&1; then
        serial="$candidate"
      fi
    fi
  fi

  if [ -z "$serial" ]; then
    cache_key=${profile:-default}
    cache_file="$(atk_cache_dir)/$cache_key.endpoint"
    if [ -f "$cache_file" ]; then
      cached_ep=$(cut -f1 "$cache_file" 2>/dev/null)
      if [ -n "$cached_ep" ]; then
        "$ADB" connect "$cached_ep" >/dev/null 2>&1
        if atk_verify_identity "$cached_ep" 0 >/dev/null 2>&1; then
          serial="$cached_ep"
        fi
      fi
    fi
  fi

  if [ -z "$serial" ]; then
    atk_die 3 DEVICE_NOT_FOUND "no device resolved (checked --serial, \$ANDROID_SERIAL, profile, config, connected devices, mdns, cache)"
  fi

  cache_key=${profile:-default}
  cache_file="$(atk_cache_dir)/$cache_key.endpoint"
  id_hash=$(printf '%s' "$serial" | cksum | awk '{print $1}')
  printf '%s\t%s\n' "$serial" "${id_hash:-0}" >"$cache_file" 2>/dev/null || true

  printf '%s\n' "$serial"
  return 0
}

# ---------------------------------------------------------------------------
# Config writing (setup.sh)
# ---------------------------------------------------------------------------

# atk_write_config <dest-file> [KEY VALUE]...
#
# Writes an adb-toolkit device.conf file at <dest-file> containing exactly
# the given KEY=VALUE pairs. Used by setup.sh to persist the wizard's
# result -- the write-side twin of atk_parse_config's read-side allowlist.
#
# - Keys are restricted to the same allowlist atk_parse_config enforces
#   (DEVICE_GUID, DEVICE_SERIAL, MODEL_TAG, EXPECTED_MANUFACTURER,
#   EXPECTED_MODEL, EXPECTED_FINGERPRINT_PREFIX). All keys are validated
#   *before* any write happens; an unknown key aborts the write entirely
#   (return 2, destination left untouched -- not created/truncated) rather
#   than silently dropping it or leaving a partial file -- callers pass
#   fixed literal keys, so this only trips on a programming error.
# - A key with an empty value is skipped (no "KEY=" line written); this
#   lets callers pass every possible key unconditionally and let
#   atk_write_config decide what's worth persisting.
# - The destination's parent directory is created (mkdir -p) if needed.
# - The file is created/truncated at mode 0600 *before* any content is
#   written, and re-chmod'd 0600 after, so the device config (which may
#   contain a serial/endpoint) is never briefly world-readable.
#
# Does not validate value characters (atk_parse_config's charset check
# governs on the read side); callers writing untrusted input should
# validate before calling this.
atk_write_config() {
  dest=${1:?atk_write_config: destination path required}
  shift

  if [ "$(($# % 2))" -ne 0 ]; then
    echo "error: atk_write_config: odd number of key/value arguments" >&2
    return 2
  fi

  # Preserve the key/value pairs so they can be walked twice: once to
  # validate every key against the allowlist, and once to write. This
  # keeps validation from touching $dest at all, so an unknown key aborts
  # the write entirely (return 2, destination left untouched) instead of
  # leaving a partial file behind.
  _atk_write_config_args=("$@")

  while [ "$#" -gt 0 ]; do
    key=${1:-}
    case "$key" in
      DEVICE_GUID | DEVICE_SERIAL | MODEL_TAG | EXPECTED_MANUFACTURER | EXPECTED_MODEL | EXPECTED_FINGERPRINT_PREFIX)
        ;;
      *)
        echo "error: atk_write_config: unknown config key: $key" >&2
        return 2
        ;;
    esac
    shift 2
  done

  set -- "${_atk_write_config_args[@]}"
  unset _atk_write_config_args

  dest_dir=$(dirname "$dest")
  mkdir -p "$dest_dir" || return 1
  : >"$dest" || return 1
  chmod 0600 "$dest" 2>/dev/null || true

  while [ "$#" -gt 0 ]; do
    key=${1:-}
    value=${2:-}
    if [ -n "$value" ]; then
      printf '%s=%s\n' "$key" "$value" >>"$dest"
    fi
    shift 2
  done

  chmod 0600 "$dest" 2>/dev/null || true
  return 0
}
