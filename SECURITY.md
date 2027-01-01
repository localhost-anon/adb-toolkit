# Security Policy

## Supported versions

adb-toolkit is in **v0.1.0 public preview**. Security fixes are made
against the latest release on `main`; there is no long-term-support branch
yet.

## Reporting a vulnerability

**Please do not open a public issue for security reports.** Use GitHub's
private vulnerability reporting instead:

1. Go to the [Security tab](https://github.com/localhost-anon/adb-toolkit/security)
   of this repository.
2. Click **"Report a vulnerability"** to open a private security advisory.

This lets us discuss and fix the issue with you before any public
disclosure. Expect a first reply within 7 days, and a fix or a plan within
30 days.

## Vulnerability classes we care about

This toolkit executes shell/PowerShell commands against a real Android
device and parses untrusted local config/list files, so the following
classes are in scope in particular:

- **Config or list execution** — `device.conf` and debloat list files must
  never be `source`d/`eval`ed/executed; a strict allowlist parser is the
  contract. A bug that lets a config or list file execute code is a
  vulnerability.
- **Command injection** — package names, list names, profile names, paths,
  and any other user- or file-supplied value must never be interpolated
  into a shell string or reach `adb`/`pm` as anything other than a
  discrete argument.
- **Path traversal** — list names, profile names, and local/remote paths
  must be validated against traversal (`..`, absolute-path escape, unsafe
  leading dashes) before touching the filesystem.
- **Wrong-device targeting** — a mutating command (`debloat apply`/
  `restore`) running against the wrong physical device (stale cache,
  device-identity mismatch, ambiguous multi-device state) is a serious
  failure mode, not just a bug.
- **Malicious debloat-list entries** — a crafted list file that disables
  security-relevant packages, references non-package strings, or otherwise
  abuses the list format.
- **CI / supply-chain issues** — workflow files, pinned action SHAs, and
  the release process itself.
- **Identifier leakage** — device serials, GUIDs, fingerprints, IPs/MACs,
  hostnames, or local paths ending up in logs, transaction files, `--json`
  output, or (especially) anything committed to the repository.

## Out of scope

General bugs with no security impact (wrong exit code on an edge case,
cosmetic output issues, etc.) — please file those as a normal
[bug report](.github/ISSUE_TEMPLATE/bug.yml) instead.
