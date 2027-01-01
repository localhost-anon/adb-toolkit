# tests/powershell/run.ps1 -- unit test harness for windows/lib/Common.psm1.
#
# Usage: ~/.local/pwsh/pwsh -NoProfile tests/powershell/run.ps1
#
# Mirrors tests/bash/run.sh: discovers every *.Tests.ps1 file in this
# directory, dot-sources it (so its Test_* functions land in THIS script's
# scope), and calls each Test_* function in definition order. Test functions
# call the Assert-* helpers defined below to accumulate $script:Total /
# $script:Failed, matching the bash harness's ok/not-ok TAP-like output.
#
# Tests that exercise a code path ending in Stop-Atk (which calls `exit`)
# MUST run that path in a CHILD pwsh process via Invoke-AtkIsolated below,
# never in-process, or they would terminate this whole harness run -- same
# constraint as bash's `env -i ... bash -c '...'` pattern documented in
# tests/bash/common.test.sh.

$ErrorActionPreference = 'Stop'

$selfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $selfDir '..\..')).Path
$script:RepoRoot = $repoRoot
$script:ModulePath = Join-Path $repoRoot 'windows\lib\Common.psm1'
$script:ShimDir = Join-Path $repoRoot 'tests\shim'

# The pwsh executable running THIS script, reused to spawn isolated child
# processes (works whether invoked as `pwsh` or via an explicit path like
# ~/.local/pwsh/pwsh).
$script:PwshExe = (Get-Process -Id $PID).Path

# Minimal system PATH and variables for scrubbed child processes. Windows
# cannot start .cmd files or PowerShell without SystemRoot and PATHEXT.
$script:SystemEnv = @{}
if ($env:OS -eq 'Windows_NT') {
  $script:SystemPath = "$env:SystemRoot\System32;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
  foreach ($name in @('SystemRoot', 'SystemDrive', 'ComSpec', 'PATHEXT', 'TEMP', 'TMP', 'OS')) {
    $script:SystemEnv[$name] = [Environment]::GetEnvironmentVariable($name)
  }
} else {
  $script:SystemPath = '/usr/bin:/bin'
}

$WarningPreference = 'SilentlyContinue'
Import-Module $script:ModulePath -Force

$script:Total = 0
$script:Failed = 0
$script:CurrentTest = ''

function Assert-Eq {
  param($Expected, $Actual, [string]$Msg = '')
  $script:Total++
  if ("$Expected" -ceq "$Actual") {
    Write-Output "ok - $($script:CurrentTest): $Msg"
  } else {
    $script:Failed++
    Write-Output "not ok - $($script:CurrentTest): $Msg (expected=[$Expected] actual=[$Actual])"
  }
}

function Assert-Ne {
  param($NotExpected, $Actual, [string]$Msg = '')
  $script:Total++
  if ("$NotExpected" -cne "$Actual") {
    Write-Output "ok - $($script:CurrentTest): $Msg"
  } else {
    $script:Failed++
    Write-Output "not ok - $($script:CurrentTest): $Msg (both=[$Actual])"
  }
}

function Assert-True {
  param([int]$Code, [string]$Msg = '')
  $script:Total++
  if ($Code -eq 0) {
    Write-Output "ok - $($script:CurrentTest): $Msg"
  } else {
    $script:Failed++
    Write-Output "not ok - $($script:CurrentTest): $Msg (exit=$Code, expected 0)"
  }
}

function Assert-Contains {
  param([string]$Haystack, [string]$Needle, [string]$Msg = '')
  $script:Total++
  if ($null -ne $Haystack -and $Haystack.Contains($Needle)) {
    Write-Output "ok - $($script:CurrentTest): $Msg"
  } else {
    $script:Failed++
    Write-Output "not ok - $($script:CurrentTest): $Msg (haystack=[$Haystack] does not contain needle=[$Needle])"
  }
}

# Invoke-AtkIsolated -- run a PowerShell command string in a brand-new,
# environment-scrubbed child pwsh process (the PS analogue of bash's
# `env -i ... bash -c '...'`). Only the env vars passed in -EnvVars exist in
# the child (plus PATH, defaulted to the real shim dir + a minimal system
# PATH unless the caller overrides it). -StdinText is written to the
# child's stdin and the stream is closed; pass '' (the default) to emulate
# `</dev/null` (a closed/empty, non-TTY stdin).
function Invoke-AtkIsolated {
  param(
    [Parameter(Mandatory = $true)][string]$Command,
    [hashtable]$EnvVars = @{},
    [string]$StdinText = ''
  )

  $vars = $script:SystemEnv.Clone()
  foreach ($k in $EnvVars.Keys) { $vars[$k] = $EnvVars[$k] }
  if (-not $vars.ContainsKey('PATH')) {
    $vars['PATH'] = "$($script:ShimDir)$([IO.Path]::PathSeparator)$($script:SystemPath)"
  }

  # Import-Module writes an "unapproved verbs" advisory to the Warning
  # stream; when merged/rendered by -Command it lands on stdout ahead of
  # real output and corrupts StdOut-based assertions. Silence it here so
  # every isolated child process gets clean stdout.
  $fullCommand = "`$WarningPreference = 'SilentlyContinue'; $Command"

  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $script:PwshExe
  # Base64 avoids quoting rules; 5.1 has no ProcessStartInfo.ArgumentList.
  $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($fullCommand))
  $psi.Arguments = "-NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $encoded"
  $psi.EnvironmentVariables.Clear()
  foreach ($k in $vars.Keys) { $psi.EnvironmentVariables[$k] = [string]$vars[$k] }
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.RedirectStandardInput = $true
  $psi.UseShellExecute = $false

  $proc = [System.Diagnostics.Process]::Start($psi)
  $proc.StandardInput.Write($StdinText)
  $proc.StandardInput.Close()
  $stdout = $proc.StandardOutput.ReadToEnd()
  $stderr = $proc.StandardError.ReadToEnd()
  $proc.WaitForExit()

  return [PSCustomObject]@{
    ExitCode = $proc.ExitCode
    StdOut   = $stdout.TrimEnd("`r", "`n")
    StdErr   = $stderr.TrimEnd("`r", "`n")
  }
}

$testFiles = Get-ChildItem -Path $selfDir -Filter '*.Tests.ps1' | Sort-Object Name
foreach ($tf in $testFiles) {
  . $tf.FullName

  $fnNames = Get-ChildItem Function: | Where-Object { $_.Name -like 'Test_*' } | Select-Object -ExpandProperty Name
  foreach ($fn in $fnNames) {
    $script:CurrentTest = "$($tf.Name):$fn"
    & $fn
  }
}

Write-Output '----'
Write-Output "$($script:Total) assertion(s), $($script:Failed) failed"
if ($script:Failed -ne 0) {
  exit 1
}
exit 0
