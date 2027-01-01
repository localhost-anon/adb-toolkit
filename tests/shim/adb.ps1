# tests/shim/adb.ps1 -- fake `adb` for Windows conformance/unit testing.
#
# Implements the EXACT same protocol as tests/shim/adb (bash). See that
# file's header comment for the authoritative protocol description. Summary:
#   - $env:ADB_FIXTURE selects tests/fixtures/adb/<name>.txt
#   - Fixture file blocks: "### <argv-match-glob>" header, followed by
#     stdout lines to replay until the next header or EOF. The glob is
#     matched against all argv joined with single spaces, using PowerShell
#     -like wildcard semantics (`*` / `?`), first match wins.
#   - No match -> exit 1, stderr "error: unmatched adb argv: <argv>"
#   - Every invocation appends one TAB-joined line of argv to $env:ADB_SHIM_LOG
#     (if set), regardless of match outcome.
#   - EXTENDED DIRECTIVES (must stay in sync with tests/shim/adb): a matched
#     block's body may contain special marker lines, recognized verbatim
#     and never printed to any stream:
#       @@EXIT <n>@@   -- sets this invocation's exit code (default 0)
#       @@STDERR@@     -- all subsequent lines in this block go to stderr
#       @@PULL_SIZE <n>@@ -- writes an <n>-byte file to this invocation's
#                            last argv element (e.g. the local destination
#                            of an `adb pull`) after replay. n=0 -> empty
#                            file. Simulates the local-disk side effect a
#                            real pull has, which this shim otherwise never
#                            performs.

$ErrorActionPreference = 'Stop'

$selfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$fixtureDir = Join-Path (Split-Path -Parent $selfDir) 'fixtures/adb'

$argvJoined = ($args -join ' ')

if ($env:ADB_SHIM_LOG) {
  ($args -join "`t") | Out-File -FilePath $env:ADB_SHIM_LOG -Append -Encoding utf8
}

if (-not $env:ADB_FIXTURE) {
  [Console]::Error.WriteLine('error: no fixture selected')
  exit 1
}

$fixtureFile = Join-Path $fixtureDir ($env:ADB_FIXTURE + '.txt')
if (-not (Test-Path $fixtureFile)) {
  [Console]::Error.WriteLine("error: fixture not found: $($env:ADB_FIXTURE)")
  exit 1
}

$lines = Get-Content -LiteralPath $fixtureFile
$found = $false
$matched = $false
$exitCode = 0
$toStderr = $false
$pullSize = $null

foreach ($line in $lines) {
  if ($line -like '### *') {
    if ($found) {
      $matched = $false
    } else {
      $pattern = $line.Substring(4)
      if ($argvJoined -like $pattern) {
        $matched = $true
        $found = $true
        $exitCode = 0
        $toStderr = $false
      } else {
        $matched = $false
      }
    }
    continue
  }

  if ($line -match '^@@EXIT (.+)@@$') {
    if ($matched) {
      $exitCode = [int]$Matches[1]
    }
    continue
  }

  if ($line -eq '@@STDERR@@') {
    if ($matched) {
      $toStderr = $true
    }
    continue
  }

  if ($line -match '^@@PULL_SIZE (.+)@@$') {
    if ($matched) {
      $pullSize = [int]$Matches[1]
    }
    continue
  }

  if ($matched) {
    if ($toStderr) {
      [Console]::Error.WriteLine($line)
    } else {
      Write-Output $line
    }
  }
}

if ($found) {
  if ($null -ne $pullSize -and $args.Count -gt 0) {
    $dest = $args[$args.Count - 1]
    if ($pullSize -gt 0) {
      $bytes = New-Object byte[] $pullSize
      [System.IO.File]::WriteAllBytes($dest, $bytes)
    } else {
      [System.IO.File]::WriteAllBytes($dest, (New-Object byte[] 0))
    }
  }
  exit $exitCode
}

[Console]::Error.WriteLine("error: unmatched adb argv: $argvJoined")
exit 1
