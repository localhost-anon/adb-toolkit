# setup.ps1 [-Check] [-Install] [common-flags] -- interactive setup wizard:
# adb presence check -> confirmed package-manager install -> wireless
# debugging pairing walkthrough -> mDNS device discovery -> write
# device.conf -> smoke test via adb-connect.ps1.
#
# PowerShell twin of setup.sh. PS 5.1-compatible syntax required (no `??`,
# no ternary `? :`, no `&&`/`||` pipeline chains).
#
# Modes:
#   (no flags), stdin is a TTY  -- run the full interactive wizard.
#   (no flags), stdin not a TTY -- same as -Check (never hangs).
#   -Check                      -- adb presence check only. Exit 0 (adb
#                                   version printed) or exit 9 (adb absent,
#                                   install guide printed).
#   -Install                    -- detect a package manager and, after
#                                   confirmation, install adb. NEVER runs
#                                   the package manager without both
#                                   -Install and an explicit confirmation
#                                   (-Yes, or an interactive y/N answer);
#                                   non-interactive stdin without -Yes
#                                   exits 8, mirroring Confirm-Atk.
#
# Exit codes: 0 ok, 2 usage, 7 user cancelled, 8 confirmation required,
# 9 adb unsupported/missing. No chmod/ACL equivalent is applied to the
# written device.conf (out of scope per the task brief).
#
# NOTE on output: functions below that terminate the process call `exit`
# directly rather than `return <int>`. In PowerShell, any unsuppressed
# `Write-Output` inside a function is added to that function's own output
# stream alongside a `return` value -- so a caller that does
# `exit (Invoke-Foo ...)` only keeps the LAST item of that combined stream
# and silently drops everything printed before it. Calling `exit` from
# inside the function sidesteps this entirely: the process terminates
# immediately after the real output has already reached the console, and
# nothing needs to be captured by the caller.

$WarningPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'windows\lib\Common.psm1') -Force

$script:PlatformToolsUrl = 'https://developer.android.com/tools/releases/platform-tools'

function Show-Usage {
  Write-Output 'usage: setup.ps1 [-Check] [-Install] [common-flags]'
  Write-Output '  (no flags)  run the full interactive setup wizard (requires a TTY)'
  Write-Output '  -Check      check for adb only; prints its version, or install guidance'
  Write-Output '  -Install    detect a package manager and install adb (with confirmation)'
}

# Show-InstallGuide <detected-pm> -- prints manual-install guidance.
function Show-InstallGuide {
  param([string]$Pm = 'none')
  Write-Output 'adb (Android Debug Bridge) was not found on PATH.'
  Write-Output ''
  Write-Output 'Download platform-tools directly:'
  Write-Output "  $script:PlatformToolsUrl"
  Write-Output ''
  Write-Output "Or install via your OS package manager. Detected package manager: $Pm"
  Write-Output "Rerun as 'setup.ps1 -Install' to have this script install it for you"
  Write-Output '(a confirmation prompt is always shown first).'
}

# Get-SetupPm -- returns the first supported package manager found on PATH
# (winget, choco, in that order); empty string if none found.
function Get-SetupPm {
  foreach ($pm in @('winget', 'choco')) {
    if (Get-Command $pm -ErrorAction SilentlyContinue) {
      return $pm
    }
  }
  return ''
}

# Install-SetupPm <pm> -- runs the install command for a detected package
# manager. Caller is responsible for confirming first (Confirm-Atk).
function Install-SetupPm {
  param([string]$Pm)
  switch ($Pm) {
    'winget' {
      & winget install --id Google.PlatformTools -e --accept-package-agreements --accept-source-agreements | Out-Host
      return ($LASTEXITCODE -eq 0)
    }
    'choco' {
      & choco install adb -y | Out-Host
      return ($LASTEXITCODE -eq 0)
    }
    default {
      [Console]::Error.WriteLine("error: Install-SetupPm: unsupported package manager: $Pm")
      return $false
    }
  }
}

# Test-SetupAdbPresent -- $true if the adb executable resolves.
function Test-SetupAdbPresent {
  $adb = Get-AtkAdbPath
  return [bool](Get-Command $adb -ErrorAction SilentlyContinue)
}

# Invoke-SetupCheckAdb -- adb presence check. Exits 0 (version printed) when
# present; exits 9 (install guide, or JSON) when absent. Never installs.
# Terminates the process itself (see NOTE above) -- never returns.
function Invoke-SetupCheckAdb {
  param([bool]$Json = $false)

  $adb = Get-AtkAdbPath
  if (Test-SetupAdbPresent) {
    $verLines = & $adb version 2>$null
    $ver = ($verLines -join "`n").Split("`n")[0]
    if ($Json) {
      $frag = '"result":{{"adb_present":true,"version":"{0}"}}' -f (ConvertTo-AtkJsonEscape $ver)
      Write-AtkJson -Command 'setup-check' -Ok $true -Fragment $frag
    } else {
      [Console]::Out.WriteLine($ver)
    }
    exit 0
  }

  $pm = Get-SetupPm
  if ($Json) {
    $pmOut = $pm
    if (-not $pmOut) { $pmOut = 'none' }
    $frag = '"result":{{"adb_present":false,"detected_pm":"{0}"}}' -f (ConvertTo-AtkJsonEscape $pmOut)
    Write-AtkJson -Command 'setup-check' -Ok $false -Fragment $frag
  } else {
    $pmOut = $pm
    if (-not $pmOut) { $pmOut = 'none' }
    Show-InstallGuide -Pm $pmOut | ForEach-Object { [Console]::Out.WriteLine($_) }
  }
  exit 9
}

# Invoke-SetupDoInstall -- the -Install flow: confirm, then install via the
# detected package manager. Delegates the confirmation gate entirely to
# Confirm-Atk (never invokes the package manager without it); Confirm-Atk
# itself exits 7/8 on decline/non-interactive refusal and never returns
# $false. Terminates the process itself (see NOTE above) -- never returns.
function Invoke-SetupDoInstall {
  param([bool]$Yes = $false, [bool]$Json = $false)

  $adb = Get-AtkAdbPath
  if (Test-SetupAdbPresent) {
    [Console]::Error.WriteLine('adb is already present; nothing to install.')
    $verLines = & $adb version 2>$null
    $ver = ($verLines -join "`n").Split("`n")[0]
    [Console]::Out.WriteLine($ver)
    exit 0
  }

  $pm = Get-SetupPm
  if (-not $pm) {
    Show-InstallGuide -Pm 'none' | ForEach-Object { [Console]::Out.WriteLine($_) }
    exit 9
  }

  Confirm-Atk -Prompt "Install adb via $pm?" -Yes $Yes -Json $Json | Out-Null

  if (-not (Install-SetupPm -Pm $pm)) {
    Stop-Atk -Code 5 -ErrCode 'ADB_FAILURE' -Message "package manager install failed (pm=$pm)" -Json $Json
  }

  Invoke-SetupCheckAdb -Json $Json
}

# Invoke-SetupPairingWalkthrough -- prints the Developer Options -> Wireless
# debugging -> `adb pair` instructions and drives the pairing prompt. Only
# ever reached from the interactive wizard (stdin is a TTY).
function Invoke-SetupPairingWalkthrough {
  [Console]::Error.WriteLine('')
  [Console]::Error.WriteLine('--- Wireless debugging pairing ---')
  [Console]::Error.WriteLine('On the device:')
  [Console]::Error.WriteLine('  1. Settings -> About phone -> tap "Build number" 7x to enable Developer')
  [Console]::Error.WriteLine('     Options (skip if already enabled).')
  [Console]::Error.WriteLine('  2. Settings -> System -> Developer options -> enable "Wireless')
  [Console]::Error.WriteLine('     debugging".')
  [Console]::Error.WriteLine('  3. Tap "Wireless debugging" -> "Pair device with pairing code" and note')
  [Console]::Error.WriteLine('     the host:port and 6-digit pairing code shown.')

  [Console]::Error.Write('Enter the pairing host:port shown on the device (blank to skip pairing): ')
  $pairEndpoint = [Console]::In.ReadLine()
  if (-not $pairEndpoint) {
    [Console]::Error.WriteLine('skipping pairing.')
    return
  }
  [Console]::Error.Write('Enter the 6-digit pairing code: ')
  $pairCode = [Console]::In.ReadLine()

  $adb = Get-AtkAdbPath
  & $adb pair $pairEndpoint $pairCode
  if ($LASTEXITCODE -ne 0) {
    [Console]::Error.WriteLine('warning: adb pair failed; continuing to device discovery.')
  }
}

# Invoke-SetupDiscoverAndWriteConfig -- runs `adb mdns services`, lets the
# user pick a device by number, and writes device.conf via Write-AtkConfig
# (only allowlisted keys, GUID never hand-typed). Returns $true if a config
# was written.
function Invoke-SetupDiscoverAndWriteConfig {
  $adb = Get-AtkAdbPath
  $mdnsOut = & $adb mdns services 2>$null

  $guidList = @()
  $endpointList = @()
  foreach ($line in $mdnsOut) {
    $parts = $line -split '\s+'
    if ($parts.Count -ge 3 -and $parts[1] -eq '_adb-tls-connect._tcp') {
      $guidList += $parts[0]
      $endpointList += $parts[2]
    }
  }

  if ($guidList.Count -eq 0) {
    [Console]::Error.WriteLine("no devices found via 'adb mdns services'.")
    return $false
  }

  [Console]::Error.WriteLine('')
  [Console]::Error.WriteLine('discovered devices:')
  for ($i = 0; $i -lt $guidList.Count; $i++) {
    [Console]::Error.WriteLine('  {0}) {1} ({2})' -f ($i + 1), $guidList[$i], $endpointList[$i])
  }

  [Console]::Error.Write("Pick a device [1-$($guidList.Count)]: ")
  $pick = [Console]::In.ReadLine()

  $pickNum = 0
  if (-not [int]::TryParse($pick, [ref]$pickNum)) {
    [Console]::Error.WriteLine("error: invalid selection: $pick")
    return $false
  }
  if ($pickNum -lt 1 -or $pickNum -gt $guidList.Count) {
    [Console]::Error.WriteLine("error: selection out of range: $pick")
    return $false
  }

  $chosenGuid = $guidList[$pickNum - 1]
  $chosenEndpoint = $endpointList[$pickNum - 1]

  & $adb connect $chosenEndpoint 2>$null | Out-Null

  $dest = Join-Path (Get-AtkConfigDir) 'device.conf'
  $pairs = [ordered]@{
    DEVICE_GUID   = $chosenGuid
    DEVICE_SERIAL = $chosenEndpoint
  }
  if (-not (Write-AtkConfig -Path $dest -Pairs $pairs)) {
    [Console]::Error.WriteLine("error: failed to write config to $dest")
    return $false
  }
  [Console]::Error.WriteLine("wrote $dest")
  return $true
}

# Invoke-SetupWizard -- the full interactive flow (only runs when stdin is
# a TTY): adb check/install -> pairing walkthrough -> mDNS discovery ->
# write config -> smoke test via windows\adb-connect.ps1. Terminates the
# process itself (see NOTE above) -- never returns.
function Invoke-SetupWizard {
  param([bool]$Yes = $false, [bool]$Json = $false)

  $adb = Get-AtkAdbPath
  $pm = ''
  if (-not (Test-SetupAdbPresent)) {
    [Console]::Error.WriteLine('adb was not found on PATH.')
    $pm = Get-SetupPm
    if ($pm) {
      Confirm-Atk -Prompt "Install adb via $pm now?" -Yes $Yes -Json $Json | Out-Null
      if (-not (Install-SetupPm -Pm $pm)) {
        Stop-Atk -Code 5 -ErrCode 'ADB_FAILURE' -Message "package manager install failed (pm=$pm)" -Json $Json
      }
    }
    if (-not (Test-SetupAdbPresent)) {
      $pmOut = $pm
      if (-not $pmOut) { $pmOut = 'none' }
      Show-InstallGuide -Pm $pmOut | ForEach-Object { [Console]::Out.WriteLine($_) }
      exit 9
    }
  }

  $verLines = & $adb version 2>$null
  $ver = ($verLines -join "`n").Split("`n")[0]
  [Console]::Error.WriteLine("adb found: $ver")

  Invoke-SetupPairingWalkthrough

  if (-not (Invoke-SetupDiscoverAndWriteConfig)) {
    [Console]::Error.WriteLine('config not written; you can re-run setup.ps1, or copy device.conf.example by hand.')
    exit 0
  }

  [Console]::Error.WriteLine('')
  [Console]::Error.WriteLine('--- smoke test ---')
  & (Join-Path $PSScriptRoot 'windows\adb-connect.ps1')
  exit $LASTEXITCODE
}

# --- main --------------------------------------------------------------

$flags = Read-AtkCommonFlags -Argv $args

if ($flags.Help) { Show-Usage; exit 0 }
if ($flags.Version) { Write-Output 'adb-toolkit 0.1.0'; exit 0 }

$checkRequested = $false
$installRequested = $false
$extra = @()
foreach ($a in $flags.Args) {
  switch ($a) {
    '--check' { $checkRequested = $true }
    '-Check' { $checkRequested = $true }
    '--install' { $installRequested = $true }
    '-Install' { $installRequested = $true }
    default { $extra += $a }
  }
}
if ($extra.Count -gt 0) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "setup.ps1: unknown argument(s): $($extra -join ' ')" -Json $flags.Json
}
if ($checkRequested -and $installRequested) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message 'setup.ps1: -Check and -Install are mutually exclusive' -Json $flags.Json
}

if ($installRequested) {
  Invoke-SetupDoInstall -Yes $flags.Yes -Json $flags.Json
  exit 1
}

if ($checkRequested) {
  Invoke-SetupCheckAdb -Json $flags.Json
  exit 1
}

if (-not [Console]::IsInputRedirected) {
  Invoke-SetupWizard -Yes $flags.Yes -Json $flags.Json
  exit 1
} else {
  Invoke-SetupCheckAdb -Json $flags.Json
  exit 1
}
