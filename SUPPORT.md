# Support

## Getting help

Use [GitHub Issues](https://github.com/localhost-anon/adb-toolkit/issues)
for bugs, feature requests and usage questions. Security issues go through
private reporting — see [SECURITY.md](SECURITY.md), not a public issue.

## What's supported

| Component | Supported range |
|---|---|
| Operating system | macOS, Linux (any modern distro), Windows 10/11 |
| bash (macOS/Linux) | bash 3.2+ (the repo deliberately targets macOS's stock `/bin/bash` 3.2 — no bash 4+ features) |
| PowerShell (Windows) | Windows PowerShell 5.1+ and PowerShell 7.x (`pwsh`) |
| adb (platform-tools) | any reasonably current `adb` on `PATH`; run `adb --version` to check yours |

### Tested OEM / device coverage

The only debloat list shipped in v0.1.0 (`samsung/oneui/safe`) targets
**Samsung One UI** on Android 14 to 16. Its `metadata.conf` has no entry in
`TESTED_MODELS` yet, so no tested device is recorded. This is **not** a claim
that the list is safe on other OEMs, other Samsung models, or untested
Android/One UI versions. The core tools (`adb-connect`, `adb-app`,
`adb-shot`, `adb-rec`, `adb-pull-dir`) are generic ADB operations and are
not OEM-specific.

## Filing a bug report

Please use the
[bug report template](.github/ISSUE_TEMPLATE/bug.yml) and include:

- The exact command you ran (including flags)
- The full output (stdout **and** stderr) — redact any serial numbers,
  GUIDs, or other identifiers before pasting
- Your OS and version
- Your `adb --version` output
- Your PowerShell version (`$PSVersionTable.PSVersion`), if on Windows
- Whether you were on the bash tools, the PowerShell tools, or both

Reports missing this information may be closed and asked to be reopened
once it's provided — it's usually the difference between a same-day fix
and a report that goes nowhere.
