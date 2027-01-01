#!/usr/bin/env bash
# setup.sh [--check|--install] [common-flags] -- interactive setup wizard:
# adb presence check -> confirmed package-manager install -> wireless
# debugging pairing walkthrough -> mDNS device discovery -> write
# device.conf -> smoke test via adb-connect.
#
# Modes:
#   (no flags), stdin is a TTY  -- run the full interactive wizard.
#   (no flags), stdin not a TTY -- same as --check (never hangs).
#   --check                     -- adb presence check only. Exit 0 (adb
#                                   version printed) or exit 9 (adb absent,
#                                   install guide printed).
#   --install                   -- detect a package manager and, after
#                                   confirmation, install adb. NEVER runs
#                                   the package manager without both
#                                   --install and an explicit confirmation
#                                   (--yes, or an interactive y/N answer);
#                                   non-interactive stdin without --yes
#                                   exits 8, mirroring atk_confirm.
#
# Exit codes: 0 ok, 2 usage, 7 user cancelled, 8 confirmation required,
# 9 adb unsupported/missing (after --check or --install with no package
# manager available).
set -u

SETUP_DIR=$(cd "$(dirname "$(realpath "$0")")" && pwd)
# shellcheck source=/dev/null
source "$SETUP_DIR/bin/lib/common.sh"

PLATFORM_TOOLS_URL="https://developer.android.com/tools/releases/platform-tools"

usage() {
  cat <<'EOF'
usage: setup.sh [--check] [--install] [common-flags]
  (no flags)  run the full interactive setup wizard (requires a TTY)
  --check     check for adb only; prints its version, or install guidance
  --install   detect a package manager and install adb (with confirmation)
EOF
}

# setup_install_guide <detected-pm> -- prints manual-install guidance to
# stdout (caller redirects to stderr when appropriate).
setup_install_guide() {
  pm=${1:-none}
  cat <<EOF
adb (Android Debug Bridge) was not found on PATH.

Download platform-tools directly:
  $PLATFORM_TOOLS_URL

Or install via your OS package manager. Detected package manager: $pm
Rerun as 'setup.sh --install' to have this script install it for you
(a confirmation prompt is always shown first).
EOF
}

# setup_detect_pm -- echoes the first supported package manager found on
# PATH (brew, apt-get, dnf, pacman, in that order); returns 1 with no
# output if none is found.
setup_detect_pm() {
  for pm in brew apt-get dnf pacman; do
    if command -v "$pm" >/dev/null 2>&1; then
      printf '%s\n' "$pm"
      return 0
    fi
  done
  return 1
}

# setup_pm_install <pm> -- runs the install command for a detected package
# manager. Caller is responsible for confirming first (atk_confirm).
setup_pm_install() {
  pm=$1
  case "$pm" in
    brew) brew install android-platform-tools ;;
    apt-get) sudo apt-get update && sudo apt-get install -y android-tools-adb ;;
    dnf) sudo dnf install -y android-tools ;;
    pacman) sudo pacman -Sy --noconfirm android-tools ;;
    *)
      echo "error: setup_pm_install: unsupported package manager: $pm" >&2
      return 1
      ;;
  esac
}

# setup_adb_present -- 0 if $ADB resolves (name on PATH or an executable
# path), 1 otherwise.
setup_adb_present() {
  command -v "$ADB" >/dev/null 2>&1
}

# setup_check_adb -- adb presence check. Exit 0 (version printed on stdout,
# or JSON with --json) when present; exit 9 (install guide on stderr, or
# JSON with --json) when absent. Never installs anything.
setup_check_adb() {
  if setup_adb_present; then
    ver=$("$ADB" version 2>/dev/null | head -n1)
    if [ "$ATK_JSON" = "1" ]; then
      frag=$(printf '"result":{"adb_present":true,"version":"%s"}' "$(atk_json_escape "$ver")")
      atk_emit_json "setup-check" true "$frag"
    else
      echo "$ver"
    fi
    return 0
  fi

  pm=$(setup_detect_pm || true)
  if [ "$ATK_JSON" = "1" ]; then
    frag=$(printf '"result":{"adb_present":false,"detected_pm":"%s"}' "$(atk_json_escape "${pm:-none}")")
    atk_emit_json "setup-check" false "$frag"
  else
    setup_install_guide "${pm:-none}" >&2
  fi
  return 9
}

# setup_do_install -- the --install flow: confirm, then install via the
# detected package manager. Delegates the confirmation gate entirely to
# atk_confirm (never invokes the package manager without it); atk_confirm
# itself exits 7/8 on decline/non-interactive refusal and never returns
# false.
setup_do_install() {
  if setup_adb_present; then
    echo "adb is already present; nothing to install." >&2
    "$ADB" version
    return 0
  fi

  pm=$(setup_detect_pm || true)
  if [ -z "$pm" ]; then
    setup_install_guide "none" >&2
    return 9
  fi

  atk_confirm "Install adb via $pm?"

  if ! setup_pm_install "$pm"; then
    atk_die 5 ADB_FAILURE "package manager install failed (pm=$pm)"
  fi

  setup_check_adb
}

# setup_wireless_pairing_walkthrough -- prints the Developer Options ->
# Wireless debugging -> `adb pair` instructions and drives the pairing
# prompt. Only ever reached from the interactive wizard (stdin is a TTY).
setup_wireless_pairing_walkthrough() {
  cat <<'EOF'

--- Wireless debugging pairing ---
On the device:
  1. Settings -> About phone -> tap "Build number" 7x to enable Developer
     Options (skip if already enabled).
  2. Settings -> System -> Developer options -> enable "Wireless
     debugging".
  3. Tap "Wireless debugging" -> "Pair device with pairing code" and note
     the host:port and 6-digit pairing code shown.
EOF
  printf 'Enter the pairing host:port shown on the device (blank to skip pairing): '
  read -r pair_endpoint
  if [ -z "$pair_endpoint" ]; then
    echo "skipping pairing." >&2
    return 0
  fi
  printf 'Enter the 6-digit pairing code: '
  read -r pair_code
  if ! "$ADB" pair "$pair_endpoint" "$pair_code"; then
    echo "warning: adb pair failed; continuing to device discovery." >&2
  fi
}

# setup_discover_and_write_config -- runs `adb mdns services`, lets the
# user pick a device by number, and writes device.conf via
# atk_write_config (only allowlisted keys, 0600, GUID never hand-typed).
# Echoes the chosen DEVICE_GUID on stdout (empty if none chosen/written).
setup_discover_and_write_config() {
  mdns_out=$("$ADB" mdns services 2>/dev/null)
  candidates=$(printf '%s\n' "$mdns_out" | awk '$2=="_adb-tls-connect._tcp"{print $1"\t"$3}')

  if [ -z "$candidates" ]; then
    echo "no devices found via 'adb mdns services'." >&2
    return 1
  fi

  echo "" >&2
  echo "discovered devices:" >&2
  i=0
  guid_list=()
  endpoint_list=()
  while IFS="$(printf '\t')" read -r guid endpoint; do
    [ -n "$guid" ] || continue
    i=$((i + 1))
    guid_list+=("$guid")
    endpoint_list+=("$endpoint")
    printf '  %d) %s (%s)\n' "$i" "$guid" "$endpoint" >&2
  done <<EOF
$candidates
EOF

  printf 'Pick a device [1-%d]: ' "$i" >&2
  read -r pick
  case "$pick" in
    *[!0-9]* | "") echo "error: invalid selection: $pick" >&2 ; return 1 ;;
  esac
  if [ "$pick" -lt 1 ] || [ "$pick" -gt "$i" ]; then
    echo "error: selection out of range: $pick" >&2
    return 1
  fi

  chosen_guid=${guid_list[$((pick - 1))]}
  chosen_endpoint=${endpoint_list[$((pick - 1))]}

  "$ADB" connect "$chosen_endpoint" >/dev/null 2>&1 || true

  dest="$(atk_config_dir)/device.conf"
  if ! atk_write_config "$dest" DEVICE_GUID "$chosen_guid" DEVICE_SERIAL "$chosen_endpoint"; then
    echo "error: failed to write config to $dest" >&2
    return 1
  fi
  echo "wrote $dest" >&2
  printf '%s\n' "$chosen_guid"
}

# setup_wizard -- the full interactive flow (only runs when stdin is a
# TTY): adb check/install -> pairing walkthrough -> mDNS discovery ->
# write config -> smoke test via bin/adb-connect.
setup_wizard() {
  if ! setup_adb_present; then
    echo "adb was not found on PATH." >&2
    pm=$(setup_detect_pm || true)
    if [ -n "$pm" ]; then
      atk_confirm "Install adb via $pm now?"
      if ! setup_pm_install "$pm"; then
        atk_die 5 ADB_FAILURE "package manager install failed (pm=$pm)"
      fi
    fi
    if ! setup_adb_present; then
      setup_install_guide "${pm:-none}" >&2
      return 9
    fi
  fi

  echo "adb found: $("$ADB" version 2>/dev/null | head -n1)" >&2

  setup_wireless_pairing_walkthrough

  if ! setup_discover_and_write_config >/dev/null; then
    echo "config not written; you can re-run setup.sh, or copy device.conf.example by hand." >&2
    return 0
  fi

  echo "" >&2
  echo "--- smoke test ---" >&2
  "$SETUP_DIR/bin/adb-connect"
}

# --- main --------------------------------------------------------------

atk_common_flags "$@"
if [ "$ATK_HELP" = "1" ]; then
  usage
  exit 0
fi
if [ "$ATK_VERSION" = "1" ]; then
  echo "adb-toolkit 0.1.0"
  exit 0
fi

check_requested=0
install_requested=0
extra=()
for a in "${ATK_ARGS[@]+"${ATK_ARGS[@]}"}"; do
  case "$a" in
    --check) check_requested=1 ;;
    --install) install_requested=1 ;;
    *) extra+=("$a") ;;
  esac
done
if [ "${#extra[@]}" -gt 0 ]; then
  atk_die 2 USAGE "setup.sh: unknown argument(s): ${extra[*]}"
fi
if [ "$check_requested" = "1" ] && [ "$install_requested" = "1" ]; then
  atk_die 2 USAGE "setup.sh: --check and --install are mutually exclusive"
fi

if [ "$install_requested" = "1" ]; then
  setup_do_install
  exit $?
fi

if [ "$check_requested" = "1" ]; then
  setup_check_adb
  exit $?
fi

if [ -t 0 ]; then
  setup_wizard
  exit $?
else
  setup_check_adb
  exit $?
fi
