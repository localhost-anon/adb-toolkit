<h1 align="center">adb-toolkit</h1>

<p align="center">
  <strong>Scripted ADB that you can read, undo and automate.</strong><br>
  Wireless connect, app control, screenshots, screen recording, folder pull and reversible debloat lists, for macOS, Linux and Windows.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT"></a>
  <a href="https://github.com/localhost-anon/adb-toolkit/stargazers"><img src="https://img.shields.io/github/stars/localhost-anon/adb-toolkit?style=flat&logo=github" alt="GitHub stars"></a>
  <a href="https://github.com/localhost-anon/adb-toolkit/network/members"><img src="https://img.shields.io/github/forks/localhost-anon/adb-toolkit?style=flat&logo=github" alt="GitHub forks"></a>
  <a href="https://github.com/localhost-anon/adb-toolkit/releases/latest"><img src="https://img.shields.io/github/v/release/localhost-anon/adb-toolkit?logo=github" alt="Latest release"></a>
  <a href="https://github.com/localhost-anon/adb-toolkit/commits/main"><img src="https://img.shields.io/github/last-commit/localhost-anon/adb-toolkit?logo=github" alt="Last commit"></a>
  <br>
  <a href="https://github.com/localhost-anon/adb-toolkit/actions/workflows/ci.yml"><img src="https://github.com/localhost-anon/adb-toolkit/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://github.com/localhost-anon/adb-toolkit/actions/workflows/privacy-audit.yml"><img src="https://github.com/localhost-anon/adb-toolkit/actions/workflows/privacy-audit.yml/badge.svg?branch=main" alt="Privacy audit"></a>
  <a href="#prerequisites"><img src="https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20%7C%20Windows-4F46E5" alt="Platforms: macOS, Linux, Windows"></a>
  <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/status-v0.1.0%20preview-orange" alt="Status: v0.1.0 preview"></a>
  <a href="CONTRIBUTING.md"><img src="https://img.shields.io/badge/PRs-welcome-brightgreen.svg" alt="PRs welcome"></a>
</p>

<p align="center">
  <a href="#quickstart">Quickstart</a> ·
  <a href="#tools">Tools</a> ·
  <a href="#debloat-safety">Debloat safety</a> ·
  <a href="#exit-codes">Exit codes</a> ·
  <a href="#json-output">JSON output</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <img src="docs/demo.gif" width="800" alt="Terminal demo: connect, preview a debloat list, apply it and restore it">
  <br>
  <sub>Recorded with a simulated device (the fake <code>adb</code> in <code>tests/shim</code>).</sub>
</p>

**Quick install** (macOS, Linux; for Windows see [Quickstart](#quickstart)):

```bash
git clone https://github.com/localhost-anon/adb-toolkit.git
cd adb-toolkit
./setup.sh --check
export PATH="$PWD/bin:$PATH"
adb-connect
```

A small set of scripted ADB helpers — wireless connect, app control,
screenshot, screen-record, directory pull — plus curated, per-device
**debloat lists** with transaction-based, reversible apply/restore. Ships
identical bash (`bin/`) and PowerShell (`windows/`) implementations, so it
works the same on macOS, Linux, and Windows.

**Positioning:** a small, transparent, reversible, automation-friendly ADB
toolkit — not another aggressive Android debloater. Every mutating action is
disable-only, transaction-logged, restorable, and `--json`-capable, so it's
safe to drive from a script, a cron job, or an AI agent, not just a human at
a terminal.

> **Status: v0.1.0 — public preview.** The CLI contract (flags, exit codes,
> JSON schema) is expected to be stable but not yet guaranteed across minor
> versions. See [Roadmap](#roadmap) and [CHANGELOG.md](CHANGELOG.md).

## Prerequisites

> **You need exactly one thing: `adb` (Android Debug Bridge) on your
> `PATH`.** Everything else in this repo is plain bash/PowerShell with no
> other runtime dependencies.

| OS | Install |
|---|---|
| macOS | `brew install android-platform-tools` |
| Debian/Ubuntu | `sudo apt install adb` |
| Fedora | `sudo dnf install android-tools` |
| Arch | `sudo pacman -S android-tools` |
| Windows | `winget install Google.PlatformTools` or `choco install adb` |
| Manual (any OS) | download **platform-tools** directly from Google: <https://developer.android.com/tools/releases/platform-tools> |

Don't want to pick one yourself? Run the setup wizard instead — it detects
your package manager, walks you through wireless-debugging pairing, and
checks that `adb` actually works:

```bash
./setup.sh --check      # just check, never installs anything
./setup.sh --install    # detect a package manager and install adb (asks first)
```

```powershell
.\setup.ps1 -Check
.\setup.ps1 -Install
```

On the device: enable **Developer Options → USB debugging** (and, for
wireless use, **Wireless debugging**).

## Quickstart

```bash
git clone https://github.com/localhost-anon/adb-toolkit.git
cd adb-toolkit
./setup.sh --check          # checks for adb; prints install help if it is missing
export PATH="$PWD/bin:$PATH"
adb-connect                 # resolves + verifies your device, prints its endpoint
```

```powershell
git clone https://github.com/localhost-anon/adb-toolkit.git
cd adb-toolkit
.\setup.ps1 -Check
$env:PATH = "$PWD\windows;$env:PATH"
.\windows\adb-connect.ps1
```

Every tool accepts the same set of common flags: `--help --version
--profile <name> --serial <id> --config <path> --json --quiet --verbose
--no-color --timeout <s>`. Mutating commands (`debloat apply`/`restore`)
additionally accept `--dry-run --yes --force`.

## Tools

### adb-connect

Resolves the target device (via `--serial`, `$ANDROID_SERIAL`, a saved
profile, `device.conf`, the single connected device, or mDNS discovery),
verifies its identity against any configured expectations, and prints the
endpoint.

The tools do not guess. If more than one device is connected and you did not
choose one, they stop with exit `3`. If the profile or config file you chose
is missing or malformed, they stop with exit `2`.

```bash
adb-connect                       # resolve, verify, print endpoint/serial
adb-connect --strict               # exit 4 (instead of a warning) on identity mismatch
adb-connect --json
# {"schema_version":"1.0","ok":true,"command":"connect","result":{"serial":"...","endpoint":"...","manufacturer":"...","model":"...","android_version":"..."}}
```

### adb-app

Launch, stop, or inspect apps; list installed packages. Deliberately has
**no `clear`** subcommand — this toolkit never wipes app data.

```bash
adb-app list
adb-app info com.example.app
adb-app launch com.example.app
adb-app stop com.example.app
```

### adb-shot

Screenshot to a timestamped PNG (or `$ADB_TOOLKIT_OUT`, or an explicit
`--outfile`). Refuses to overwrite an existing file unless you pass
`--force`.

```bash
adb-shot                                # ./shot-YYYYmmdd-HHMMSS.png
adb-shot --outfile ~/Desktop/shot.png --force
```

### adb-rec

Screen-record for a bounded duration (1-180s, default 10s) to
`./recording.mp4` or `--outfile`. An existing file is overwritten. Turn the
device screen on first: if the recording is empty, `adb-rec` deletes the empty
file and exits `5`. Interruption-safe: SIGINT/
SIGTERM stop the remote recorder cleanly, the file is only pulled after the
recorder stops, and the remote copy is only deleted after a successful
pull (its path is printed and preserved on pull failure).

```bash
adb-rec --seconds 15 --bit-rate 6000000 --size 1280x720 --outfile ./demo.mp4
```

### adb-pull-dir

Pulls an ADB-accessible remote directory into a local, timestamped
subdirectory. **Not a backup tool**: it only reaches directories `adb`
itself can read (no app-private data), it has no restore path, and it never
deletes anything remote.

```bash
adb-pull-dir /sdcard/DCIM/Camera ~/Downloads
# lands in ~/Downloads/pulldir-YYYYmmdd-HHMMSS/
```

### debloat — plan / apply / restore walkthrough

`debloat` disables (never uninstalls) packages from a curated list, using
`pm disable-user --user 0`. Every `apply` records a transaction *before*
touching the device, so it can always be replayed by `restore`.

Lists are addressed as `<vendor>/<skin>/<name>` — v0.1.0 ships one:
`samsung/oneui/safe` (see [Debloat safety](#debloat-safety) below).

**1. `plan` — read-only preview, mutates nothing:**

```console
$ debloat plan samsung/oneui/safe
com.facebook.katana: will_disable
com.facebook.appmanager: will_disable
com.facebook.services: absent
com.facebook.system: absent
com.samsung.android.bixby.agent: already_disabled
com.samsung.android.bixby.wakeup: absent
...
```

(`apply --dry-run` shows the identical preview and also mutates nothing.)

**2. `apply` — records the transaction, then disables:**

```console
$ debloat apply samsung/oneui/safe --yes
com.facebook.katana     enabled   disable ok
com.facebook.appmanager enabled   disable ok
com.facebook.services   absent    skip    absent
...
com.samsung.android.bixby.agent  disabled  skip  already_disabled
transaction: 20260730T044232Z
```

Each line is `package  state_before  action  result` (tab-separated on
stdout). Without `--yes` and a TTY you're prompted for confirmation first;
without `--yes` and a non-TTY stdin, `apply` refuses and exits `8`
(`CONFIRMATION_REQUIRED`) rather than hanging. A package `pm disable-user`
fails on is recorded as a failure and the overall command exits `6`
(partial success) — it never aborts the whole run.

**3. `restore` — replays the transaction:**

```console
$ debloat restore latest --yes
restored from transaction: 20260730T044232Z
```

`debloat status <list>`, `debloat history`, and `debloat show <tx-id>`
let you inspect current disposition, past transactions, and a specific
transaction's detail without mutating anything.

## Debloat safety

- **Disable-only, never uninstall.** `apply` calls `pm disable-user --user
  0`; nothing is ever uninstalled or wiped.
- **Every `apply` is a recorded transaction** (id, timestamp, device
  identity, list + its sha256, and a before/action/result row per package)
  written to the local cache dir *before* any package is touched.
- **`restore` preserves prior state — it never blind-enables a list.** A
  package that was already disabled *before* `apply` (by you, by the OEM,
  by another tool) stays disabled after `restore`; only packages this
  toolkit itself disabled are re-enabled. If the connected device's
  identity has changed since the transaction was recorded, `restore`
  refuses (exit `4`) unless you pass `--force`. The check compares the
  endpoint or serial, the manufacturer and the model. A wireless device that
  has a new port also counts as changed.
- **The wrong device is refused.** If your config or profile sets
  `EXPECTED_MANUFACTURER`, `EXPECTED_MODEL` or
  `EXPECTED_FINGERPRINT_PREFIX`, `apply` and `restore` exit `4` on a
  mismatch, before they change a package. `--force` turns this into a warning.
- **Never "universally safe."** Each list
  ships a `metadata.conf` (`VENDOR`, `SKIN`, `ANDROID_MIN`/`MAX`,
  `RISK_LEVEL`, `TESTED_MODELS`, `MAINTAINER`, `LAST_VERIFIED`) and every
  package entry in the list file is `#`-annotated with what it is and what
  disabling it does. v0.1.0 ships one **`safe`**-tier list only:
  `samsung/oneui/safe`, seeded from a private Samsung One UI reference
  list. This is not a claim that the list is safe on every Samsung device
  or every Android/One UI version. `TESTED_MODELS` is empty in v0.1.0: no
  tested device is recorded yet. Run `plan` before `apply`, and read the
  comment above each package in the list.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | ok |
| 2 | usage / config error |
| 3 | device not found |
| 4 | identity mismatch |
| 5 | adb failure |
| 6 | partial success |
| 7 | user cancelled |
| 8 | confirmation required (non-interactive stdin, mutating command without `--yes`) |
| 9 | unsupported device |
| 10 | reserved for timeout (`--timeout` is accepted, but v0.1.0 does not enforce it) |
| 11 | local filesystem failure |

## JSON output

Pass `--json` to get exactly one JSON document on stdout (no banners, no
ANSI), with a `schema_version` field and, on error, a machine-readable code
with `retryable`/`suggested_actions`. Everything else — progress,
confirmation prompts, warnings — goes to stderr, so `--json --quiet` output
is always script-safe to pipe straight into `jq`.

## Privacy

adb-toolkit has **no telemetry, no analytics, no phone-home of any kind.**
Every operation is a direct `adb` call between your host and your device;
nothing leaves that pair. Debloat transactions and the device endpoint
cache are written to your local OS cache directory only, keyed by profile
name or an identity hash — never a raw serial, never uploaded anywhere.

## Contributing your device's list

The `samsung/oneui/safe` list is a starting point, not a finished
catalogue. If you've verified a package's purpose/effect on your own
device (and can restore it cleanly), a debloat-list contribution is
welcome — see the
[debloat-list issue template](.github/ISSUE_TEMPLATE/debloat-list.yml) and
[CONTRIBUTING.md](CONTRIBUTING.md) for the requirements (documented
consequences, restore-verified, no personal identifiers, MIT license
grant).

## Roadmap (v0.2.0, not yet built)

- Additional OEM lists and an "advanced"/riskier tier alongside `safe`
- A machine-readable capabilities manifest
- JSON Schemas for every `--json` output shape
- Stable operation IDs + JSONL transaction logs, with idempotency keys
- A policy file (e.g. restrict which lists/ops are allowed in a given
  environment)
- Output redaction flags for sharing logs safely
- An agent-integration guide, and an MCP adapter

See [CHANGELOG.md](CHANGELOG.md) for what shipped in v0.1.0.

## License

[MIT](LICENSE)
