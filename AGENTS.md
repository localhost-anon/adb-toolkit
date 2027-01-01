# adb-toolkit — notes for coding agents

Scripted ADB helpers and reversible debloat lists. Read `README.md` first.

## Layout
- `bin/` bash tools, `bin/lib/common.sh` shared code. `windows/` is the PowerShell twin,
  with `windows/lib/Common.psm1`.
- `debloat/debloat.sh` holds the bash debloat logic. Lists live in `debloat/lists/<vendor>/<skin>/`.
- `tests/shim/` is a fake `adb`. Tests never need a real device.

## Commands
- `bash tests/bash/run.sh` — bash unit tests.
- `bash tests/conformance/run.sh bin` — shared cases (needs `jq`).
- `pwsh -File tests/powershell/run.ps1` and `pwsh -File tests/conformance/run.ps1 windows`.
- `scripts/privacy-audit` — run it before every change you hand back.

## Rules
- Change `bin/` and `windows/` together, and add a case in `tests/conformance/cases/`.
- bash 3.2 only: no associative arrays, no `mapfile`, no `${var,,}`.
- Never `source` or `eval` a config or list file.
- Debloat disables packages. It never uninstalls them and never clears app data.
- Record the transaction before the first change on the device.
- No serials, GUIDs, IP addresses or home paths in any file. Use the test values in `tests/fixtures/`.
- Do not run `debloat apply` or `restore` on a connected device unless the user asks for it.
