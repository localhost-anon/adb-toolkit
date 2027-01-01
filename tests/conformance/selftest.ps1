# tests/conformance/selftest.ps1 -- regression test for env isolation
# between conformance cases in run.ps1 (mirrors selftest.sh; see that
# file's header comment for the full rationale).
#
# Only meaningfully runnable on Windows/pwsh with run.ps1's target commands
# available. If pwsh isn't available on this machine, this script is a
# no-op you invoke via `pwsh tests/conformance/selftest.ps1` -- if pwsh
# itself is missing, skip it (see wrapper note below) rather than failing.
#
# Usage: pwsh tests/conformance/selftest.ps1
# Exits 0 on pass, nonzero on failure.

$ErrorActionPreference = 'Stop'

$selfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$shimDir = Join-Path (Split-Path -Parent $selfDir) 'shim'
$stagedDir = Join-Path ([IO.Path]::GetTempPath()) ("atkconfself-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stagedDir -Force | Out-Null
$stagedCase = Join-Path $stagedDir 'zzz-selftest-env-isolation.json'

function Remove-StagedCase {
  Remove-Item -LiteralPath $stagedDir -Recurse -Force -ErrorAction SilentlyContinue
}

try {
  $json = @'
[
  {
    "name": "selftest-env-case1-sets-var",
    "adb_fixture": "one-wireless",
    "env": { "ATK_SELFTEST": "1" },
    "command": ["pwsh", "-NoProfile", "-Command", "if ($env:ATK_SELFTEST) { $env:ATK_SELFTEST } else { 'unset' }"],
    "expected_exit_code": 0,
    "expected_stdout_regex": "^1$"
  },
  {
    "name": "selftest-env-case2-must-not-inherit",
    "adb_fixture": "one-wireless",
    "command": ["pwsh", "-NoProfile", "-Command", "if ($env:ATK_SELFTEST) { $env:ATK_SELFTEST } else { 'unset' }"],
    "expected_exit_code": 0,
    "expected_stdout_regex": "^unset$"
  }
]
'@
  Set-Content -LiteralPath $stagedCase -Value $json -NoNewline

  $output = & pwsh -NoProfile -File (Join-Path $selfDir 'run.ps1') -CasesDir $stagedDir $shimDir 2>&1 | Out-String
  $status = $LASTEXITCODE

  Write-Host $output

  $ok = $true

  if ($output -notmatch 'PASS selftest-env-case1-sets-var') {
    Write-Error 'selftest FAIL: case1 (sets ATK_SELFTEST) did not pass'
    $ok = $false
  }

  if ($output -notmatch 'PASS selftest-env-case2-must-not-inherit') {
    Write-Error 'selftest FAIL: case2 (must not inherit ATK_SELFTEST from case1) did not pass -- env leaked across cases'
    $ok = $false
  }

  if (-not $ok) {
    Write-Host 'selftest: FAILED'
    exit 1
  }

  Write-Host 'selftest: PASSED (env isolation between cases confirmed)'
  exit 0
}
finally {
  Remove-StagedCase
}
