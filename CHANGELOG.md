# Changelog

All notable changes to this project are documented in this file.

## [0.1.0] - 2027-01-01 (public preview)

Initial public preview release.

A small, transparent, reversible, automation-friendly ADB toolkit, with
identical bash (`bin/`) and PowerShell (`windows/`) implementations for
macOS, Linux, and Windows.

**Tools:** `adb-connect` (device resolution + identity verification),
`adb-app` (launch/stop/info/list, deliberately no `clear`), `adb-shot`
(screenshot), `adb-rec` (interruption-safe screen recording that fails with
exit `5` instead of saving an empty file), `adb-pull-dir`
(ADB-accessible directory pull, not a backup tool).

**Debloat:** transaction-based `plan`/`apply`/`status`/`history`/`show`/
`restore`, disable-only (`pm disable-user`, never uninstall), every `apply`
recorded as a transaction before it mutates anything, `restore` replays the
recorded transaction so previously-disabled packages stay disabled. Ships
one curated list, `samsung/oneui/safe`, `#`-annotated per package.

**Core contracts:** `device.conf`/list files are never `source`d or
`eval`ed (strict allowlist parser); device identity verification against
`EXPECTED_*` config keys, enforced before `debloat apply` and `restore`; endpoint cache and debloat transactions live in
the OS cache dir, never in the repo, never keyed by a raw serial; shared
CLI contract (`--help --version --profile --serial --config --json --quiet
--verbose --no-color --timeout`, plus `--dry-run --yes --force` on mutating
commands); non-interactive-safe (mutating commands without `--yes` on
non-TTY stdin exit `8`, never hang); `--json` output is a single document
on stdout with a `schema_version` field; shared exit-code contract across
every tool (see README).

**Testing/CI:** unit tests (`tests/bash`, `tests/powershell`) and shared
conformance fixtures (`tests/conformance`) run identical cases against both
the bash and PowerShell implementations via a fake `adb` shim; shellcheck
+ PSScriptAnalyzer + `scripts/privacy-audit` run in CI on every push/PR.

**Governance:** MIT license, `SECURITY.md` (private reporting via GitHub
security advisories), `SUPPORT.md`, `CONTRIBUTING.md`, Contributor
Covenant 2.1 `CODE_OF_CONDUCT.md`, issue/PR templates.

This is a **preview** release: the CLI/JSON contract is intended to be
stable but is not yet guaranteed across minor versions. See the Roadmap
section of [README.md](README.md) for what's planned for v0.2.0.
