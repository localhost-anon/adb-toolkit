## What does this change?

<!-- Short description of the change and why. -->

## Checklist

- [ ] `bash tests/bash/run.sh` passes
- [ ] `bash tests/conformance/run.sh bin` passes
- [ ] `pwsh -File tests/powershell/run.ps1` passes (and `powershell.exe` on Windows, if available)
- [ ] `pwsh -File tests/conformance/run.ps1 windows` passes
- [ ] `shellcheck` passes on changed bash files
- [ ] `Invoke-ScriptAnalyzer` passes on changed PowerShell files
- [ ] `scripts/privacy-audit` passes (no personal identifiers introduced)
- [ ] If this changes tool behavior (a flag, exit code, validation rule,
      output shape): **both** `bin/` and `windows/` were updated together,
      with a shared conformance case added/updated under
      `tests/conformance/cases/`
- [ ] Docs (`README.md` and/or other governance files) updated if
      user-visible behavior changed

## Debloat list contribution only

<!-- Delete this section if not applicable. -->

- [ ] Every package has a `#` comment documenting its purpose and the
      effect of disabling it
- [ ] `metadata.conf` records the tested device model(s) and Android/skin
      version range (no personal identifiers)
- [ ] `plan` → `apply` → `restore` was verified to round-trip cleanly on
      the tested device
- [ ] I agree this contribution is licensed under this repository's MIT
      license, and that I have the right to contribute it
