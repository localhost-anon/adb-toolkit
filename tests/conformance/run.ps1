# tests/conformance/run.ps1 -- language-agnostic conformance runner (PowerShell side).
#
# Usage: tests/conformance/run.ps1 [-CasesDir <dir>] <bin-dir>
#   Mirrors tests/conformance/run.sh exactly (same CONFORMANCE CASE SCHEMA --
#   see that file's header comment for the authoritative spec). <bin-dir> is
#   prepended to PATH, followed by the shim dir (tests/shim, so `adb.cmd` /
#   `adb.ps1` resolve to the fake adb unless <bin-dir> provides its own).
#
#   -CasesDir overrides the default cases directory (tests/conformance/cases)
#   -- used by selftest.ps1 to run its own staged case in isolation without
#   touching the real cases/ dir.
#
# No external dependency: uses PowerShell's native ConvertFrom-Json /
# ConvertTo-Json instead of jq (run.sh's dev-only dependency).

param(
  [Parameter(Mandatory = $true)]
  [string]$BinDir,

  [string]$CasesDir
)

$ErrorActionPreference = 'Stop'

$selfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$shimDir = Join-Path (Split-Path -Parent $selfDir) 'shim'

# Canonicalize bin-dir to an absolute path *before* any per-case cd (each
# case runs in a fresh per-case cwd -- see below). Left relative, it would
# be prepended to PATH verbatim and stop resolving once the cwd changes.
try {
  $BinDir = (Resolve-Path -LiteralPath $BinDir -ErrorAction Stop).Path
} catch {
  Write-Error "error: bin-dir '$BinDir' is not a directory"
  exit 2
}

if ($CasesDir) {
  try {
    $casesDir = (Resolve-Path -LiteralPath $CasesDir -ErrorAction Stop).Path
  } catch {
    Write-Error "error: -CasesDir '$CasesDir' is not a directory"
    exit 2
  }
} else {
  $casesDir = Join-Path $selfDir 'cases'
}

function Test-JsonSubset {
  param($Expected, $Actual)
  if ($Expected -is [System.Management.Automation.PSCustomObject]) {
    if (-not ($Actual -is [System.Management.Automation.PSCustomObject])) { return $false }
    foreach ($prop in $Expected.PSObject.Properties) {
      $key = $prop.Name
      if (-not ($Actual.PSObject.Properties.Name -contains $key)) { return $false }
      if (-not (Test-JsonSubset -Expected $prop.Value -Actual $Actual.$key)) { return $false }
    }
    return $true
  } elseif ($Expected -is [array]) {
    $actualArr = @($Actual)
    $expectedArr = @($Expected)
    if ($actualArr.Count -ne $expectedArr.Count) { return $false }
    for ($idx = 0; $idx -lt $expectedArr.Count; $idx++) {
      if (-not (Test-JsonSubset -Expected $expectedArr[$idx] -Actual $actualArr[$idx])) { return $false }
    }
    return $true
  } else {
    return ($Expected -eq $Actual)
  }
}

$total = 0
$failed = 0

# Names of env vars set for the *previous* case's `env` block. Before
# applying a new case's env, every name recorded here is removed first, so
# a case never silently inherits an earlier case's env vars.
$prevCaseEnvKeys = @()

$caseFiles = Get-ChildItem -Path $casesDir -Filter '*.json' -File
foreach ($caseFile in $caseFiles) {
  $raw = Get-Content -LiteralPath $caseFile.FullName -Raw
  $parsed = $raw | ConvertFrom-Json
  if ($parsed -is [System.Array]) {
    $caseList = $parsed
  } else {
    $caseList = @($parsed)
  }

  foreach ($case in $caseList) {
    $total++
    $name = $case.name
    $fixture = $case.adb_fixture
    $expExit = $case.expected_exit_code
    $command = $case.command

    $env:ADB_FIXTURE = $fixture
    $logFile = New-TemporaryFile
    $env:ADB_SHIM_LOG = $logFile.FullName

    # Fresh per-case cwd; populate any requested pre_files before running
    # (Task 2+; mirrors run.sh's pre_files handling -- see its header
    # comment for the schema: plain path string or {path, content}).
    $caseCwd = Join-Path ([IO.Path]::GetTempPath()) ("atkconf-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $caseCwd -Force | Out-Null
    if ($case.PSObject.Properties.Name -contains 'pre_files') {
      foreach ($pf in $case.pre_files) {
        if ($pf -is [string]) {
          $pfPath = $pf; $pfContent = ''
        } else {
          $pfPath = $pf.path
          $pfContent = if ($pf.PSObject.Properties.Name -contains 'content') { $pf.content } else { '' }
        }
        $pfFull = Join-Path $caseCwd $pfPath
        New-Item -ItemType Directory -Path (Split-Path -Parent $pfFull) -Force | Out-Null
        Set-Content -LiteralPath $pfFull -Value $pfContent -NoNewline
      }
    }

    # Isolate atk_cache_dir()/atk_config_dir() (which key off $HOME /
    # $env:USERPROFILE and the XDG_*_HOME vars) to a fresh per-case
    # directory. Without this, a real cached device endpoint written by one
    # case's atk_resolve_device call would leak into and pollute a later
    # case in the same suite run. Mirrors run.sh's equivalent isolation.
    $homeDir = Join-Path $caseCwd '.home'
    New-Item -ItemType Directory -Path $homeDir -Force | Out-Null
    $env:HOME = $homeDir
    $env:USERPROFILE = $homeDir
    $env:XDG_CACHE_HOME = Join-Path $homeDir '.cache'
    $env:XDG_CONFIG_HOME = Join-Path $homeDir '.config'

    foreach ($k in $prevCaseEnvKeys) {
      Remove-Item -Path "Env:\$k" -ErrorAction SilentlyContinue
    }
    $prevCaseEnvKeys = @()

    if ($case.PSObject.Properties.Name -contains 'env') {
      foreach ($p in $case.env.PSObject.Properties) {
        [Environment]::SetEnvironmentVariable($p.Name, [string]$p.Value, 'Process')
        $prevCaseEnvKeys += $p.Name
      }
    }

    $oldPath = $env:PATH
    $env:PATH = "$BinDir$([IO.Path]::PathSeparator)$shimDir$([IO.Path]::PathSeparator)$oldPath"

    $exe = $command[0]
    $rest = @()
    if ($command.Count -gt 1) { $rest = $command[1..($command.Count - 1)] }

    # Bare tool names (e.g. "adb-connect") have no .cmd/.exe wrapper on
    # Windows the way the bash tools do on PATH, so `& $exe` alone would
    # fail to resolve. If <bin-dir>/<exe>.ps1 exists, invoke it explicitly.
    $psCandidate = Join-Path $BinDir "$exe.ps1"
    if (Test-Path -LiteralPath $psCandidate -PathType Leaf) {
      $exe = $psCandidate
    }

    $stdinVal = $null
    if ($case.PSObject.Properties.Name -contains 'stdin') { $stdinVal = [string]$case.stdin }

    $prevLocation = Get-Location
    Set-Location -LiteralPath $caseCwd
    try {
      if ($null -ne $stdinVal) {
        $actualStdout = ($stdinVal | & $exe @rest 2>"$($logFile.FullName).stderr") -join "`n"
      } else {
        $actualStdout = ('' | & $exe @rest 2>"$($logFile.FullName).stderr") -join "`n"
      }
      $actualExit = $LASTEXITCODE
    } catch {
      $actualStdout = ''
      $actualExit = 1
    } finally {
      Set-Location -LiteralPath $prevLocation
    }

    $env:PATH = $oldPath

    $ok = $true
    $reasons = @()

    if ($actualExit -ne $expExit) {
      $ok = $false
      $reasons += "exit_code(expected=$expExit,actual=$actualExit)"
    }

    if ($case.PSObject.Properties.Name -contains 'expected_stdout_regex') {
      if ($actualStdout -notmatch $case.expected_stdout_regex) {
        $ok = $false
        $reasons += "stdout_regex_mismatch(/$($case.expected_stdout_regex)/)"
      }
    }

    if ($case.PSObject.Properties.Name -contains 'expected_stdout_json_subset') {
      try {
        $actualJson = $actualStdout | ConvertFrom-Json
        if (-not (Test-JsonSubset -Expected $case.expected_stdout_json_subset -Actual $actualJson)) {
          $ok = $false
          $reasons += 'stdout_json_subset_mismatch'
        }
      } catch {
        $ok = $false
        $reasons += 'stdout_not_valid_json'
      }
    }

    if (($case.PSObject.Properties.Name -contains 'expect_no_stdout_ansi') -and $case.expect_no_stdout_ansi) {
      if ($actualStdout.Contains([char]27)) {
        $ok = $false
        $reasons += 'stdout_contains_ansi'
      }
    }

    if ($case.PSObject.Properties.Name -contains 'expected_output_file') {
      $outFilePath = $case.expected_output_file.path
      $outFileMinBytes = 0
      if ($case.expected_output_file.PSObject.Properties.Name -contains 'min_bytes') {
        $outFileMinBytes = [int]$case.expected_output_file.min_bytes
      }
      $outFileFull = Join-Path $caseCwd $outFilePath
      if (-not (Test-Path -LiteralPath $outFileFull -PathType Leaf)) {
        $ok = $false
        $reasons += "output_file_missing($outFilePath)"
      } else {
        $outFileSize = (Get-Item -LiteralPath $outFileFull).Length
        if ($outFileSize -lt $outFileMinBytes) {
          $ok = $false
          $reasons += "output_file_too_small(expected>=$outFileMinBytes,actual=$outFileSize)"
        }
      }
    }

    if ($case.PSObject.Properties.Name -contains 'expected_shim_log_contains') {
      $logContent = ""
      if (Test-Path -LiteralPath $logFile.FullName) {
        $logContent = Get-Content -LiteralPath $logFile.FullName -Raw -ErrorAction SilentlyContinue
      }
      if ($null -eq $logContent) { $logContent = "" }
      foreach ($needle in $case.expected_shim_log_contains) {
        if (-not $logContent.Contains($needle)) {
          $ok = $false
          $reasons += "shim_log_missing($needle)"
        }
      }
    }

    if ($case.PSObject.Properties.Name -contains 'expected_shim_log_not_contains') {
      $logContent = ""
      if (Test-Path -LiteralPath $logFile.FullName) {
        $logContent = Get-Content -LiteralPath $logFile.FullName -Raw -ErrorAction SilentlyContinue
      }
      if ($null -eq $logContent) { $logContent = "" }
      foreach ($needle in $case.expected_shim_log_not_contains) {
        if ($logContent.Contains($needle)) {
          $ok = $false
          $reasons += "shim_log_unexpected($needle)"
        }
      }
    }

    if ($ok) {
      Write-Host "PASS $name"
    } else {
      $failed++
      Write-Host "FAIL $name - $($reasons -join ' ')"
      Write-Host "  stdout: $actualStdout"
    }

    Remove-Item -LiteralPath $logFile.FullName -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath "$($logFile.FullName).stderr" -ErrorAction SilentlyContinue
  }
}

Write-Host '----'
Write-Host "$total case(s), $failed failed"
if ($failed -ne 0) { exit 1 }
exit 0
