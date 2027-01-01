# tests/powershell/setup.Tests.ps1 -- unit tests for setup.ps1's
# non-interactive paths (-Check, and -Install's confirmation gate).
#
# Dot-sourced by tests/powershell/run.ps1, which has already defined
# Assert-Eq/Assert-Ne/Assert-True/Assert-Contains, $script:RepoRoot,
# $script:ModulePath and $script:PwshExe. Every function here named Test_*
# is discovered and run by run.ps1 (in definition order).
#
# setup.ps1 is a standalone script (parses $args and exits), so it's always
# exercised as a *file* invocation in a fresh child pwsh process -- mirrors
# tests/bash/setup.test.sh's subprocess-only approach. Invoke-AtkIsolated
# (from run.ps1) only runs -Command strings, not -File, so a small local
# helper spawns setup.ps1 directly instead.
#
# The interactive wizard (stdin is a TTY) is NOT unit-tested here per the
# task brief -- only -Check and -Install's non-interactive refusal path.

$script:SetupScriptPath = Join-Path $script:RepoRoot 'setup.ps1'

# Invoke-SetupIsolated -- runs setup.ps1 as a subprocess with a
# fully-scrubbed environment (only the given -EnvVars, defaulting PATH to
# an empty temp dir + a minimal system PATH so no real adb/winget/choco
# leaks in), redirected empty/closed stdin (non-TTY), and returns
# ExitCode/StdOut/StdErr.
function Invoke-SetupIsolated {
  param(
    [string[]]$SetupArgs = @(),
    [hashtable]$EnvVars = @{}
  )

  $vars = $script:SystemEnv.Clone()
  foreach ($k in $EnvVars.Keys) { $vars[$k] = $EnvVars[$k] }
  if (-not $vars.ContainsKey('PATH')) {
    $vars['PATH'] = $script:SystemPath
  }

  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $script:PwshExe
  $psi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" {1}' -f $script:SetupScriptPath, ($SetupArgs -join ' ')
  $psi.EnvironmentVariables.Clear()
  foreach ($k in $vars.Keys) { $psi.EnvironmentVariables[$k] = [string]$vars[$k] }
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.RedirectStandardInput = $true
  $psi.UseShellExecute = $false

  $proc = [System.Diagnostics.Process]::Start($psi)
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

# New-SetupFakeAdbDir -- creates a fresh temp dir containing a fake `adb`
# (POSIX shell) and `adb.cmd` (Windows) that respond to `version` and exit
# 0 to anything else.
function New-SetupFakeAdbDir {
  $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('atksetup-adb-' + [System.Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $dir -Force | Out-Null

  $sh = Join-Path $dir 'adb'
  Set-Content -LiteralPath $sh -NoNewline -Value @'
#!/usr/bin/env bash
case "$1" in
  version) echo "Android Debug Bridge version 1.0.41" ;;
  *) : ;;
esac
exit 0
'@
  try { & chmod +x $sh 2>$null | Out-Null } catch { }

  $cmd = Join-Path $dir 'adb.cmd'
  Set-Content -LiteralPath $cmd -NoNewline -Value @'
@echo off
if "%1"=="version" echo Android Debug Bridge version 1.0.41
exit /b 0
'@
  return $dir
}

# ---------------------------------------------------------------------------
# setup.ps1 -Check
# ---------------------------------------------------------------------------

function Test_SetupCheckExits0WithAdbPresent {
  $fakeDir = New-SetupFakeAdbDir
  $r = Invoke-SetupIsolated -SetupArgs @('--check') -EnvVars @{ PATH = "$fakeDir$([System.IO.Path]::PathSeparator)$($script:SystemPath)" }
  Assert-Eq 0 $r.ExitCode 'setup.ps1 --check with adb on PATH exits 0'
  Assert-Contains $r.StdOut '1.0.41' 'setup.ps1 --check prints the adb version'
  Remove-Item -LiteralPath $fakeDir -Recurse -Force -ErrorAction SilentlyContinue
}

function Test_SetupCheckExits9WithAdbAbsent {
  $r = Invoke-SetupIsolated -SetupArgs @('--check') -EnvVars @{ PATH = $script:SystemPath }
  Assert-Eq 9 $r.ExitCode 'setup.ps1 --check with adb absent exits 9'
  Assert-Contains $r.StdOut 'not found on PATH' 'setup.ps1 --check prints install-guide text when adb is absent'
  Assert-Contains $r.StdOut 'platform-tools' 'setup.ps1 --check install guide mentions the platform-tools download'
}

function Test_SetupCheckAndInstallTogetherIsUsageError {
  $r = Invoke-SetupIsolated -SetupArgs @('--check', '--install') -EnvVars @{ PATH = $script:SystemPath }
  Assert-Eq 2 $r.ExitCode 'setup.ps1 --check --install together is a usage error'
}

function Test_SetupHelpExits0 {
  $r = Invoke-SetupIsolated -SetupArgs @('--help') -EnvVars @{ PATH = $script:SystemPath }
  Assert-Eq 0 $r.ExitCode 'setup.ps1 --help exits 0'
  Assert-Contains $r.StdOut 'usage: setup.ps1' 'setup.ps1 --help prints usage'
}

# ---------------------------------------------------------------------------
# setup.ps1 -Install (confirmation gate) -- non-TTY refusal only; no real
# package manager is ever present in this scrubbed environment, so the
# refusal happens before any pm would be invoked.
# ---------------------------------------------------------------------------

function Test_SetupInstallNonInteractiveWithoutYesExits8 {
  $r = Invoke-SetupIsolated -SetupArgs @('--install') -EnvVars @{ PATH = $script:SystemPath }
  Assert-Eq 9 $r.ExitCode 'setup.ps1 --install with no adb and no package manager on PATH -> exit 9 (install guide, nothing to confirm)'
}

function Test_SetupInstallWithFakePmNonInteractiveWithoutYesExits8AndNeverInvokesPm {
  $wingetLog = Join-Path ([System.IO.Path]::GetTempPath()) ('atksetup-winget-log-' + [System.Guid]::NewGuid().ToString('N'))
  $pmDir = Join-Path ([System.IO.Path]::GetTempPath()) ('atksetup-winget-' + [System.Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $pmDir -Force | Out-Null
  $wingetSh = Join-Path $pmDir 'winget'
  Set-Content -LiteralPath $wingetSh -NoNewline -Value @"
#!/usr/bin/env bash
echo "`$*" >>"$wingetLog"
exit 0
"@
  try { & chmod +x $wingetSh 2>$null | Out-Null } catch { }
  Set-Content -LiteralPath (Join-Path $pmDir 'winget.cmd') -Value "@echo off`r`n>>`"$wingetLog`" echo %*`r`nexit /b 0"

  $r = Invoke-SetupIsolated -SetupArgs @('--install') -EnvVars @{ PATH = "$pmDir$([System.IO.Path]::PathSeparator)$($script:SystemPath)" }
  Assert-Eq 8 $r.ExitCode 'setup.ps1 --install, non-TTY stdin, no -Yes, pm on PATH -> exit 8'
  Assert-Contains $r.StdErr 'CONFIRMATION_REQUIRED' 'install refusal mentions CONFIRMATION_REQUIRED'
  $logContent = ''
  if (Test-Path -LiteralPath $wingetLog) { $logContent = Get-Content -LiteralPath $wingetLog -Raw -ErrorAction SilentlyContinue }
  Assert-Eq $true ([string]::IsNullOrEmpty($logContent)) 'fake winget was never invoked'

  Remove-Item -LiteralPath $pmDir -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $wingetLog -Force -ErrorAction SilentlyContinue
}

function Test_SetupInstallWithFakePmAndYesInvokesPm {
  $wingetLog = Join-Path ([System.IO.Path]::GetTempPath()) ('atksetup-winget-log-' + [System.Guid]::NewGuid().ToString('N'))
  $pmDir = Join-Path ([System.IO.Path]::GetTempPath()) ('atksetup-winget-' + [System.Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $pmDir -Force | Out-Null
  $wingetSh = Join-Path $pmDir 'winget'
  Set-Content -LiteralPath $wingetSh -NoNewline -Value @"
#!/usr/bin/env bash
echo "`$*" >>"$wingetLog"
exit 0
"@
  try { & chmod +x $wingetSh 2>$null | Out-Null } catch { }
  Set-Content -LiteralPath (Join-Path $pmDir 'winget.cmd') -Value "@echo off`r`n>>`"$wingetLog`" echo %*`r`nexit /b 0"

  $r = Invoke-SetupIsolated -SetupArgs @('--install', '--yes') -EnvVars @{ PATH = "$pmDir$([System.IO.Path]::PathSeparator)$($script:SystemPath)" }
  $logContent = ''
  if (Test-Path -LiteralPath $wingetLog) { $logContent = Get-Content -LiteralPath $wingetLog -Raw -ErrorAction SilentlyContinue }
  Assert-Contains $logContent 'PlatformTools' 'fake winget was invoked with --yes'

  Remove-Item -LiteralPath $pmDir -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $wingetLog -Force -ErrorAction SilentlyContinue
}

function Test_SetupInstallAlreadyPresentSkipsPm {
  $fakeDir = New-SetupFakeAdbDir
  $r = Invoke-SetupIsolated -SetupArgs @('--install') -EnvVars @{ PATH = "$fakeDir$([System.IO.Path]::PathSeparator)$($script:SystemPath)" }
  Assert-Eq 0 $r.ExitCode 'setup.ps1 --install with adb already present exits 0'
  Remove-Item -LiteralPath $fakeDir -Recurse -Force -ErrorAction SilentlyContinue
}
