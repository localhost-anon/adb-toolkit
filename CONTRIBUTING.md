# Contributing to adb-toolkit

Thanks for helping. These scripts run against real devices, so two things come
first: every change can be undone, and bash and PowerShell behave the same.

## Before you start

- **Bugs:** open an issue with the bug form. Remove serials, GUIDs and IP addresses first.
- **Features and behavior changes:** open an issue first, so we agree on the
  idea before you write code.
- **Security problems:** do not open an issue. Read [SECURITY.md](SECURITY.md).
- Small fixes (typos, docs, an obvious bug) can go straight to a pull request.

By taking part you agree to the [Code of Conduct](CODE_OF_CONDUCT.md).

## Dev-only dependencies

- `jq` is required to run `tests/conformance/run.sh` (JSON parsing and the
  stdout-json-subset comparison). It is a **development/test dependency
  only** — no runtime tool in `bin/` or `windows/` depends on it.
  `tests/conformance/run.ps1` has no external dependency; it uses
  PowerShell's built-in `ConvertFrom-Json`.
- bash tooling in this repo targets **bash 3.2** compatibility (macOS ships
  3.2 as `/bin/bash`), so it works out of the box on macOS without Homebrew
  bash. Do not use associative arrays, `mapfile`/`readarray`, or other
  bash 4+ features anywhere in this repo.

## Tests

- `tests/conformance/run.sh <bin-dir>` / `tests/conformance/run.ps1 <bin-dir>`
  run every case under `tests/conformance/cases/*.json` against the tools in
  `<bin-dir>`, with the fake `adb` shim (`tests/shim/`) on `PATH`. See the
  header comment in `tests/conformance/run.sh` for the case schema.
- The fake `adb` shim protocol is documented at the top of `tests/shim/adb`.
- `tests/bash/run.sh` runs the bash unit tests; `tests/powershell/run.ps1`
  runs the PowerShell unit tests.

## Before opening a PR

Run all of the following locally and make sure they're clean:

```bash
bash tests/bash/run.sh
bash tests/conformance/run.sh bin
pwsh -File tests/powershell/run.ps1        # or powershell.exe on Windows
pwsh -File tests/conformance/run.ps1 windows
shellcheck bin/adb-app bin/adb-connect bin/adb-pull-dir bin/adb-rec \
  bin/adb-shot bin/debloat debloat/debloat.sh scripts/privacy-audit setup.sh
# PSScriptAnalyzer (from a pwsh session):
#   Invoke-ScriptAnalyzer -Path windows,setup.ps1 -Recurse
scripts/privacy-audit
```

Every pull request runs these checks, and all must pass before merge:

| Check | What it runs |
|---|---|
| bash (ubuntu-latest), bash (macos-latest) | shellcheck, bash unit tests, conformance tests |
| powershell (windows-latest) | PSScriptAnalyzer, unit and conformance tests on PowerShell 7 and 5.1 |
| privacy-audit | `scripts/privacy-audit` |
| Secret scan (gitleaks) | gitleaks over the branch history |

The maintainer reviews every pull request and merges it with a squash merge.
Checks for a first-time contributor start after the maintainer approves the run.

## bash and PowerShell must move together

Every tool in this repo ships as a bash implementation (`bin/`) **and** an
equivalent PowerShell implementation (`windows/`). Any behavior change —
a new flag, a changed exit code, a different validation rule — must be
made in both implementations in the same PR, together with a **shared
conformance case** under `tests/conformance/cases/*.json` that exercises
the new/changed behavior against both `bin/` and `windows/`. A PR that
changes only one side, or that changes behavior without a new/updated
conformance case, will be asked to add the other half before merge.

## Contributing to a debloat list

Debloat lists are the highest-trust content in this repo — they tell the
tool which packages to disable on someone else's device — so contributions
are held to a higher bar than code changes. A debloat-list PR must include:

- **Per-package purpose and effect**, as a `#` comment directly above each
  package line in the list file: what the package is, and what disabling
  it via `pm disable-user` actually does (what breaks, if anything).
- **The device(s) and Android/OEM-skin version(s) you tested on**, recorded
  in that list's `metadata.conf` (`TESTED_MODELS`, `ANDROID_MIN`/`MAX`).
  No personal device identifiers (serials, GUIDs, IMEIs) — model name and
  Android/skin version only.
- **Confirmation you verified `debloat restore` round-trips cleanly** —
  i.e. `plan` → `apply` → `restore` leaves the device in its original
  state, and a package you had already disabled yourself stayed disabled.
  Check the debloat-list issue/PR checkbox for this.
- **An explicit MIT license grant for the contribution**: by submitting a
  debloat-list entry, you agree it is licensed under this repository's MIT
  license, and that you have the right to contribute it.
- **No personal identifiers anywhere in the diff** — no serials, GUIDs,
  IPs/MACs, hostnames, or home paths. `scripts/privacy-audit` runs in CI
  and will fail the PR if it finds any; run it locally first.

See the
[debloat-list issue template](.github/ISSUE_TEMPLATE/debloat-list.yml) for
the exact fields expected.
