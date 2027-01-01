#!/usr/bin/env bash
# debloat.sh <plan|apply|status|history|show|restore> [list|tx-id] [common-flags]
# -- transaction-based, reversible debloat via `pm disable-user`/`pm enable`.
# Exit codes: 0 ok, 2 usage, 3 device not found, 4 identity mismatch,
# 6 partial success, 7 user cancelled, 8 confirmation required.
#
# Transactions are written as TSV files under
# <cache>/state/<profile-or-serial-hash>/<UTC-timestamp>.tsv :
#   line 1: "# tx_id=... timestamp=... profile=... serial_hash=...
#            manufacturer=... model=... android_version=... fingerprint=...
#            user=... list_name=... list_sha256=..." (single line, key=value
#            tokens, space separated)
#   line 2+: package<TAB>state_before<TAB>action<TAB>result
set -u

# Use BASH_SOURCE (not $0) to resolve this file's own directory: $0 is the
# top-level script name, which is wrong when debloat.sh is sourced (as
# tests/bash/debloat.test.sh does via DEBLOAT_TEST_SOURCE=1) rather than
# executed directly.
DEBLOAT_DIR=$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")" && pwd)
# shellcheck source=/dev/null
source "$DEBLOAT_DIR/../bin/lib/common.sh"

usage() {
  cat <<'EOF'
usage: debloat.sh plan <list> [common-flags]
       debloat.sh apply <list> [common-flags] [--dry-run] [--yes]
       debloat.sh status <list> [common-flags]
       debloat.sh history [common-flags]
       debloat.sh show <tx-id> [common-flags]
       debloat.sh restore <latest|tx-id> [common-flags] [--yes] [--force]
EOF
}

# --- helpers ----------------------------------------------------------------

# debloat_valid_list <name> -- lists are addressed as
# "<vendor>/<skin>/<name>" (e.g. samsung/oneui/safe), resolved to
# debloat/lists/<name>.txt. Rejects anything that could escape that
# directory or isn't a plain relative path.
debloat_valid_list() {
  n=${1:-}
  [ -n "$n" ] || return 1
  case "$n" in
    /* | */ | *..* | *//*)
      return 1
      ;;
  esac
  case "$n" in
    *[!A-Za-z0-9_/-]*)
      return 1
      ;;
  esac
  return 0
}

debloat_sha256_file() {
  f=$1
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$f" | awk '{print $1}'
  else
    shasum -a 256 "$f" | awk '{print $1}'
  fi
}

# debloat_pkg_state <pkg> -- echoes enabled|disabled|absent, using the
# $debloat_disabled_raw / $debloat_enabled_raw sets gathered once per run.
debloat_pkg_state() {
  pkg=$1
  if printf '%s\n' "$debloat_disabled_raw" | grep -qx "$pkg"; then
    echo disabled
  elif printf '%s\n' "$debloat_enabled_raw" | grep -qx "$pkg"; then
    echo enabled
  else
    echo absent
  fi
}

debloat_state_key() {
  if [ -n "${ATK_PROFILE:-}" ]; then
    printf '%s\n' "$ATK_PROFILE"
  else
    printf '%s\n' "$1"
  fi
}

# When DEBLOAT_TEST_SOURCE=1, stop here after defining the helpers above.
# Used exclusively by tests/bash/debloat.test.sh to unit-test the helper
# functions in isolation, without also running the CLI's argument-parsing/
# device-resolution/exit flow below (which assumes real "$@" and a device).
if [ "${DEBLOAT_TEST_SOURCE:-0}" = "1" ]; then
  # shellcheck disable=SC2317 # reached only when sourced by the unit tests
  return 0 2>/dev/null || exit 0
fi

# --- argument parsing ---------------------------------------------------

atk_common_flags "$@"
if [ "$ATK_HELP" = "1" ]; then
  usage
  exit 0
fi
if [ "$ATK_VERSION" = "1" ]; then
  echo "adb-toolkit 0.1.0"
  exit 0
fi

sub=${ATK_ARGS[0]:-}
arg=${ATK_ARGS[1]:-}

case "$sub" in
  plan | apply | status)
    if [ -z "$arg" ]; then
      atk_die 2 USAGE "debloat $sub requires a list name"
    fi
    if ! debloat_valid_list "$arg"; then
      atk_die 2 USAGE "invalid list name: $arg"
    fi
    ;;
  show)
    if [ -z "$arg" ]; then
      atk_die 2 USAGE "debloat show requires a tx-id"
    fi
    ;;
  restore)
    if [ -z "$arg" ]; then
      atk_die 2 USAGE "debloat restore requires 'latest' or a tx-id"
    fi
    ;;
  history) ;;
  "")
    atk_die 2 USAGE "debloat requires a subcommand: plan|apply|status|history|show|restore"
    ;;
  *)
    atk_die 2 USAGE "unknown debloat subcommand: $sub"
    ;;
esac

if [ "${#ATK_ARGS[@]}" -gt 2 ]; then
  atk_die 2 USAGE "debloat: too many arguments"
fi

# --- list loading (plan/apply/status) ---------------------------------------

if [ "$sub" = "plan" ] || [ "$sub" = "apply" ] || [ "$sub" = "status" ]; then
  list_file="$(atk_root)/debloat/lists/$arg.txt"
  if [ ! -f "$list_file" ]; then
    atk_die 2 USAGE "list not found: $arg"
  fi
  list_sha256=$(debloat_sha256_file "$list_file")
  packages=""
  while IFS= read -r rawline || [ -n "$rawline" ]; do
    line="${rawline%$'\r'}"
    case "$line" in
      "" | "#"*) continue ;;
    esac
    if atk_valid_package "$line"; then
      packages="${packages}${line}
"
    fi
  done <"$list_file"
fi

# --- device resolution (every subcommand needs a resolved endpoint,
# except `show`, which only reads a transaction file by id) ----------------

if [ "$sub" != "show" ]; then
  # Load in this shell: CFG_* set inside $(atk_resolve_device) would be lost,
  # and the identity check below would then have nothing to compare.
  atk_load_config
  serial=$(atk_resolve_device)
  rc=$?
  if [ "$rc" -ne 0 ]; then
    [ -n "$serial" ] && printf '%s\n' "$serial"
    exit "$rc"
  fi
  serial_hash=$(printf '%s' "$serial" | cksum | awk '{print $1}')
  state_key=$(debloat_state_key "$serial_hash")
  state_dir="$(atk_cache_dir)/state/$state_key"

  # Commands that change packages must never run on an unexpected device.
  if [ "$sub" = "apply" ] || [ "$sub" = "restore" ]; then
    if [ "$ATK_FORCE" = "1" ]; then
      atk_verify_identity "$serial" 0 || true
    else
      atk_verify_identity "$serial" 1
    fi
  fi
fi

# debloat_prop <name>: a device property as one safe header token. The device
# controls this text, so it must not be able to add tokens or lines.
debloat_prop() {
  value=$("$ADB" -s "$serial" shell getprop "$1" 2>/dev/null | tr -d '\r')
  printf '%s' "$value" | tr '[:space:][:cntrl:]' '_'
}

# --- plan / status (read-only) ----------------------------------------------

if [ "$sub" = "plan" ] || [ "$sub" = "status" ]; then
  debloat_disabled_raw=$("$ADB" -s "$serial" shell pm list packages -d 2>/dev/null | sed 's/^package://' | tr -d '\r')
  debloat_enabled_raw=$("$ADB" -s "$serial" shell pm list packages -e 2>/dev/null | sed 's/^package://' | tr -d '\r')

  items=""
  human=""
  while IFS= read -r pkg; do
    [ -z "$pkg" ] && continue
    state=$(debloat_pkg_state "$pkg")
    case "$state" in
      disabled) disposition=already_disabled ;;
      absent) disposition=absent ;;
      enabled) disposition=will_disable ;;
    esac
    esc_pkg=$(atk_json_escape "$pkg")
    frag=$(printf '{"package":"%s","state_before":"%s","disposition":"%s"}' "$esc_pkg" "$state" "$disposition")
    if [ -z "$items" ]; then items="$frag"; else items="$items,$frag"; fi
    human="${human}${pkg}: ${disposition}
"
  done <<EOF
$packages
EOF

  if [ "$ATK_JSON" = "1" ]; then
    frag=$(printf '"result":{"action":"%s","list_name":"%s","list_sha256":"%s","serial":"%s","packages":[%s]}' \
      "$sub" "$(atk_json_escape "$arg")" "$(atk_json_escape "$list_sha256")" "$(atk_json_escape "$serial")" "$items")
    atk_emit_json "debloat" true "$frag"
  else
    printf '%s' "$human"
  fi
  exit 0
fi

# --- apply -------------------------------------------------------------

if [ "$sub" = "apply" ]; then
  debloat_disabled_raw=$("$ADB" -s "$serial" shell pm list packages -d 2>/dev/null | sed 's/^package://' | tr -d '\r')
  debloat_enabled_raw=$("$ADB" -s "$serial" shell pm list packages -e 2>/dev/null | sed 's/^package://' | tr -d '\r')

  will_disable_count=0
  rows=""
  while IFS= read -r pkg; do
    [ -z "$pkg" ] && continue
    state=$(debloat_pkg_state "$pkg")
    case "$state" in
      disabled) action=skip; result=already_disabled ;;
      absent) action=skip; result=absent ;;
      enabled)
        action=disable
        result=pending
        will_disable_count=$((will_disable_count + 1))
        ;;
    esac
    rows="${rows}${pkg}\t${state}\t${action}\t${result}\n"
  done <<EOF
$packages
EOF

  if [ "$ATK_DRY_RUN" = "1" ]; then
    if [ "$ATK_JSON" = "1" ]; then
      frag=$(printf '"result":{"action":"apply","dry_run":true,"list_name":"%s","list_sha256":"%s","serial":"%s","will_disable_count":%s}' \
        "$(atk_json_escape "$arg")" "$(atk_json_escape "$list_sha256")" "$(atk_json_escape "$serial")" "$will_disable_count")
      atk_emit_json "debloat" true "$frag"
    else
      echo "dry-run: would disable $will_disable_count package(s) from $arg"
    fi
    exit 0
  fi

  atk_confirm "Disable $will_disable_count package(s) from list $arg?"

  manufacturer=$(debloat_prop ro.product.manufacturer)
  model=$(debloat_prop ro.product.model)
  android_version=$(debloat_prop ro.build.version.release)
  fingerprint=$(debloat_prop ro.build.fingerprint)

  tx_id=$(date -u +%Y%m%dT%H%M%SZ)
  mkdir -p "$state_dir" 2>/dev/null || true
  tx_file="$state_dir/$tx_id.tsv"
  header="# tx_id=$tx_id timestamp=$tx_id profile=${ATK_PROFILE:-} serial_hash=$serial_hash manufacturer=$manufacturer model=$model android_version=$android_version fingerprint=$fingerprint user=0 list_name=$arg list_sha256=$list_sha256"

  # Phase 1: pre-mutation write (disable rows are "pending").
  {
    printf '%s\n' "$header"
    printf '%b' "$rows"
  } >"$tx_file"

  fail_count=0
  success_count=0
  final_rows=""
  items=""
  while IFS=$'\t' read -r pkg state action result; do
    [ -z "$pkg" ] && continue
    if [ "$action" = "disable" ]; then
      out=$("$ADB" -s "$serial" shell pm disable-user --user 0 "$pkg" 2>&1)
      case "$out" in
        *"new state: disabled-user"*)
          result=ok
          success_count=$((success_count + 1))
          ;;
        *)
          result=fail
          fail_count=$((fail_count + 1))
          ;;
      esac
    fi
    final_rows="${final_rows}${pkg}\t${state}\t${action}\t${result}\n"
    esc_pkg=$(atk_json_escape "$pkg")
    frag=$(printf '{"package":"%s","state_before":"%s","action":"%s","result":"%s"}' "$esc_pkg" "$state" "$action" "$result")
    if [ -z "$items" ]; then items="$frag"; else items="$items,$frag"; fi
  done <<EOF
$(printf '%b' "$rows")
EOF

  # Phase 2: final rewrite with actual results.
  {
    printf '%s\n' "$header"
    printf '%b' "$final_rows"
  } >"$tx_file"

  if [ "$success_count" -gt 0 ]; then
    state_changed=true
  else
    state_changed=false
  fi

  if [ "$ATK_JSON" = "1" ]; then
    frag=$(printf '"result":{"action":"apply","list_name":"%s","list_sha256":"%s","serial":"%s","tx_id":"%s","state_changed":%s,"packages":[%s]}' \
      "$(atk_json_escape "$arg")" "$(atk_json_escape "$list_sha256")" "$(atk_json_escape "$serial")" "$(atk_json_escape "$tx_id")" "$state_changed" "$items")
    if [ "$fail_count" -gt 0 ]; then
      atk_emit_json "debloat" false "$frag"
    else
      atk_emit_json "debloat" true "$frag"
    fi
  else
    printf '%b' "$final_rows"
    echo "transaction: $tx_id"
  fi

  if [ "$fail_count" -gt 0 ]; then
    exit 6
  fi
  exit 0
fi

# --- history -------------------------------------------------------------

if [ "$sub" = "history" ]; then
  tx_ids=""
  if [ -d "$state_dir" ]; then
    # shellcheck disable=SC2012 # tx filenames are UTC timestamps (safe for ls)
    tx_ids=$(cd "$state_dir" && ls -1 -- *.tsv 2>/dev/null | sed 's/\.tsv$//' | sort -r)
  fi
  if [ "$ATK_JSON" = "1" ]; then
    items=""
    while IFS= read -r tx; do
      [ -z "$tx" ] && continue
      esc=$(atk_json_escape "$tx")
      if [ -z "$items" ]; then items="\"$esc\""; else items="$items,\"$esc\""; fi
    done <<EOF
$tx_ids
EOF
    frag=$(printf '"result":{"action":"history","transactions":[%s]}' "$items")
    atk_emit_json "debloat" true "$frag"
  else
    printf '%s\n' "$tx_ids"
  fi
  exit 0
fi

# --- show ------------------------------------------------------------------

if [ "$sub" = "show" ]; then
  tx_id="$arg"
  tx_file=$(find "$(atk_cache_dir)/state" -maxdepth 2 -name "$tx_id.tsv" 2>/dev/null | head -n1)
  if [ -z "$tx_file" ] || [ ! -f "$tx_file" ]; then
    atk_die 2 USAGE "transaction not found: $tx_id"
  fi
  content=$(cat "$tx_file")
  if [ "$ATK_JSON" = "1" ]; then
    frag=$(printf '"result":{"action":"show","tx_id":"%s","content":"%s"}' "$(atk_json_escape "$tx_id")" "$(atk_json_escape "$content")")
    atk_emit_json "debloat" true "$frag"
  else
    printf '%s\n' "$content"
  fi
  exit 0
fi

# --- restore ---------------------------------------------------------------

if [ "$sub" = "restore" ]; then
  if [ "$arg" = "latest" ]; then
    tx_id=""
    if [ -d "$state_dir" ]; then
      # shellcheck disable=SC2012 # tx filenames are UTC timestamps (safe for ls)
      tx_id=$(cd "$state_dir" && ls -1 -- *.tsv 2>/dev/null | sed 's/\.tsv$//' | sort -r | head -n1)
    fi
    if [ -z "$tx_id" ]; then
      atk_die 2 USAGE "no transactions found to restore"
    fi
    tx_file="$state_dir/$tx_id.tsv"
  else
    tx_id="$arg"
    tx_file=$(find "$(atk_cache_dir)/state" -maxdepth 2 -name "$tx_id.tsv" 2>/dev/null | head -n1)
    if [ -z "$tx_file" ] || [ ! -f "$tx_file" ]; then
      atk_die 2 USAGE "transaction not found: $tx_id"
    fi
  fi

  header_line=$(head -n1 "$tx_file")
  recorded_hash=""
  recorded_manufacturer=""
  recorded_model=""
  # The transaction file is input, so do not expand globs from it.
  set -f
  for tok in $header_line; do
    case "$tok" in
      serial_hash=*) [ -z "$recorded_hash" ] && recorded_hash="${tok#serial_hash=}" ;;
      manufacturer=*) [ -z "$recorded_manufacturer" ] && recorded_manufacturer="${tok#manufacturer=}" ;;
      model=*) [ -z "$recorded_model" ] && recorded_model="${tok#model=}" ;;
    esac
  done
  set +f

  if [ "$ATK_FORCE" != "1" ]; then
    if [ "$recorded_hash" != "$serial_hash" ]; then
      atk_die 4 IDENTITY_MISMATCH "device changed since apply (recorded=${recorded_hash:-none}, current=$serial_hash); pass --force to override"
    fi
    # The hash covers the endpoint. An address can move to another device.
    if [ -n "$recorded_manufacturer" ] && [ "$recorded_manufacturer" != "$(debloat_prop ro.product.manufacturer)" ]; then
      atk_die 4 IDENTITY_MISMATCH "device manufacturer changed since apply; pass --force to override"
    fi
    if [ -n "$recorded_model" ] && [ "$recorded_model" != "$(debloat_prop ro.product.model)" ]; then
      atk_die 4 IDENTITY_MISMATCH "device model changed since apply; pass --force to override"
    fi
  fi

  to_restore=""
  restore_count=0
  while IFS=$'\t' read -r pkg state action result; do
    [ -z "$pkg" ] && continue
    # `adb shell` passes this to a shell on the device: names only.
    atk_valid_package "$pkg" || atk_die 2 INVALID_TRANSACTION "invalid package name in transaction $tx_id"
    if [ "$state" = "enabled" ]; then
      to_restore="${to_restore}${pkg}
"
      restore_count=$((restore_count + 1))
    fi
  done < <(tail -n +2 "$tx_file")

  if [ "$ATK_DRY_RUN" = "1" ]; then
    if [ "$ATK_JSON" = "1" ]; then
      frag=$(printf '"result":{"action":"restore","dry_run":true,"tx_id":"%s","restore_count":%s}' "$(atk_json_escape "$tx_id")" "$restore_count")
      atk_emit_json "debloat" true "$frag"
    else
      echo "dry-run: would enable $restore_count package(s) from transaction $tx_id"
    fi
    exit 0
  fi

  atk_confirm "Restore $restore_count package(s) from transaction $tx_id?"

  fail_count=0
  items=""
  while IFS= read -r pkg; do
    [ -z "$pkg" ] && continue
    out=$("$ADB" -s "$serial" shell pm enable --user 0 "$pkg" 2>&1)
    case "$out" in
      *"new state: enabled"*) result=ok ;;
      *)
        result=fail
        fail_count=$((fail_count + 1))
        ;;
    esac
    esc_pkg=$(atk_json_escape "$pkg")
    frag=$(printf '{"package":"%s","action":"enable","result":"%s"}' "$esc_pkg" "$result")
    if [ -z "$items" ]; then items="$frag"; else items="$items,$frag"; fi
  done <<EOF
$to_restore
EOF

  if [ "$ATK_JSON" = "1" ]; then
    frag=$(printf '"result":{"action":"restore","tx_id":"%s","serial":"%s","packages":[%s]}' \
      "$(atk_json_escape "$tx_id")" "$(atk_json_escape "$serial")" "$items")
    if [ "$fail_count" -gt 0 ]; then
      atk_emit_json "debloat" false "$frag"
    else
      atk_emit_json "debloat" true "$frag"
    fi
  else
    echo "restored from transaction: $tx_id"
  fi

  if [ "$fail_count" -gt 0 ]; then
    exit 6
  fi
  exit 0
fi
