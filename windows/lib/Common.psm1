# windows/lib/Common.psm1 -- shared PowerShell library for adb-toolkit tools.
#
# PowerShell twin of bin/lib/common.sh. Implements the same "Core contracts"
# section of docs/superpowers/specs/2026-07-19-adb-toolkit-design.md: config
# parsing (never sourced/eval'd), device resolution + identity verification,
# JSON output, shared exit codes, common-flag parsing, confirmation prompts.
#
# Exit codes (shared, documented in spec): 0 ok . 2 usage/config .
# 3 device not found . 4 identity mismatch . 5 adb failure .
# 6 partial success . 7 user cancelled . 8 confirmation required .
# 9 unsupported device . 10 timeout . 11 local fs failure.
#
# PS 5.1 COMPATIBILITY REQUIRED in this file's syntax (no `??`, no ternary
# `? :`, no `&&`/`||` pipeline chains). Verify on pwsh 7.4.6 is fine, but the
# code itself must stay 5.1-safe.

Set-StrictMode -Version Latest

$script:AtkLibDir = $PSScriptRoot

# Initialize all config-derived module-scope variables to empty strings at
# module load time (mirrors bash, where these are always defined, even if
# common.sh's config-parsing branch never runs because no config file was
# found). Without this, referencing $script:CFG_* before Parse-AtkConfig
# has ever run throws under `Set-StrictMode -Version Latest` ("the variable
# ... cannot be retrieved because it has not been set"), which surfaces as
# a terminating exception deep inside Resolve-AtkDevice on any no-config
# code path (e.g. the DEVICE_NOT_FOUND conformance cases).
$script:CFG_DEVICE_GUID = ''
$script:CFG_DEVICE_SERIAL = ''
$script:CFG_MODEL_TAG = ''
$script:CFG_EXPECTED_MANUFACTURER = ''
$script:CFG_EXPECTED_MODEL = ''
$script:CFG_EXPECTED_FINGERPRINT_PREFIX = ''

# ---------------------------------------------------------------------------
# Location bookkeeping
# ---------------------------------------------------------------------------

function Get-AtkRoot {
  # windows/lib -> windows -> repo root
  $root = Join-Path $script:AtkLibDir '..\..'
  return (Resolve-Path -LiteralPath $root).Path
}

function Get-AtkHomeDir {
  if ($env:HOME) { return $env:HOME }
  if ($env:USERPROFILE) { return $env:USERPROFILE }
  return $HOME
}

function Get-AtkAdbPath {
  if ($env:ADB) { return $env:ADB }
  # Ask for an application, so a script or an alias named adb never wins over
  # the real program. adb-shot also needs a full path to start the process.
  $app = Get-Command adb -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($app) { return $app.Path }
  return 'adb'
}

# Test-AtkIsMacOS -- PS 5.1-safe macOS detection. $IsMacOS only exists as an
# automatic variable on PowerShell 6+ (Core); on Windows PowerShell 5.1 it
# is simply undefined (Test-Path against the Variable: drive is safe under
# Set-StrictMode -- unlike referencing $IsMacOS directly, which would throw).
# On real Windows PowerShell 5.1 this always returns $false, which is
# correct (5.1 only ever runs on Windows), so existing Windows behavior
# (LOCALAPPDATA-based paths) is unaffected; it only flips to $true for local
# pwsh-on-macOS verification, mirroring bash's `atk_os`/`uname` darwin branch
# so conformance fixtures that hardcode a Library/Caches-based state path
# resolve identically on both implementations.
function Test-AtkIsMacOS {
  if (Test-Path Variable:IsMacOS) {
    return [bool]$IsMacOS
  }
  return $false
}

# atk_config_dir equivalent. On macOS mirrors bash's darwin branch exactly
# ($HOME/Library/Application Support/adb-toolkit), taking precedence over
# XDG_CONFIG_HOME (bash's atk_os case statement does the same -- the darwin
# branch never consults XDG_CONFIG_HOME). Elsewhere: XDG_CONFIG_HOME first
# (used by the conformance runner to isolate each case's config dir), then
# %LOCALAPPDATA% (native Windows location), then a $HOME/.config fallback
# for local pwsh verification on Linux.
function Get-AtkConfigDir {
  if (Test-AtkIsMacOS) {
    return (Join-Path (Get-AtkHomeDir) 'Library/Application Support/adb-toolkit')
  }
  if ($env:XDG_CONFIG_HOME) {
    return (Join-Path $env:XDG_CONFIG_HOME 'adb-toolkit')
  }
  if ($env:LOCALAPPDATA) {
    return (Join-Path $env:LOCALAPPDATA 'adb-toolkit\config')
  }
  return (Join-Path (Get-AtkHomeDir) '.config/adb-toolkit')
}

# atk_cache_dir equivalent. Creates the directory. Mirrors bash's darwin
# branch ($HOME/Library/Caches/adb-toolkit, taking precedence over
# XDG_CACHE_HOME -- see Get-AtkConfigDir comment) on macOS; otherwise
# $env:LOCALAPPDATA\adb-toolkit\cache per the task brief, with the same
# XDG/HOME fallbacks as Get-AtkConfigDir.
function Get-AtkCacheDir {
  if (Test-AtkIsMacOS) {
    $dir = Join-Path (Get-AtkHomeDir) 'Library/Caches/adb-toolkit'
  } elseif ($env:XDG_CACHE_HOME) {
    $dir = Join-Path $env:XDG_CACHE_HOME 'adb-toolkit'
  } elseif ($env:LOCALAPPDATA) {
    $dir = Join-Path $env:LOCALAPPDATA 'adb-toolkit\cache'
  } else {
    $dir = Join-Path (Get-AtkHomeDir) '.cache/adb-toolkit'
  }
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  return $dir
}

# atk_find_config equivalent. Echoes (returns) the config file path per the
# spec's lookup order, or $null if nothing matches.
function Find-AtkConfig {
  param([string]$Explicit = '')

  if ($Explicit) { return $Explicit }
  if ($env:ADB_TOOLKIT_CONF) { return $env:ADB_TOOLKIT_CONF }

  $cfgDirFile = Join-Path (Get-AtkConfigDir) 'device.conf'
  if (Test-Path -LiteralPath $cfgDirFile -PathType Leaf) { return $cfgDirFile }

  $root = Get-AtkRoot
  $rootFile = Join-Path $root 'device.conf'
  $rootGit = Join-Path $root '.git'
  if ((Test-Path -LiteralPath $rootFile -PathType Leaf) -and (Test-Path -LiteralPath $rootGit -PathType Container)) {
    return $rootFile
  }

  return $null
}

# ---------------------------------------------------------------------------
# Config parsing
# ---------------------------------------------------------------------------

$script:AtkConfigKeys = @('DEVICE_GUID', 'DEVICE_SERIAL', 'MODEL_TAG', 'EXPECTED_MANUFACTURER', 'EXPECTED_MODEL', 'EXPECTED_FINGERPRINT_PREFIX')

# atk_parse_config equivalent. Never sourced/eval'd -- plain line-oriented
# KEY=VALUE parsing. Sets $script:CFG_* on success. Returns $true/$false;
# writes "error: <file>:<lineno>: ..." to stderr on failure (mirrors bash's
# message text so failures are recognizable in logs).
function Parse-AtkConfig {
  param([Parameter(Mandatory = $true)][string]$Path)

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    [Console]::Error.WriteLine("error: config file not found: $Path")
    return $false
  }

  $script:CFG_DEVICE_GUID = ''
  $script:CFG_DEVICE_SERIAL = ''
  $script:CFG_MODEL_TAG = ''
  $script:CFG_EXPECTED_MANUFACTURER = ''
  $script:CFG_EXPECTED_MODEL = ''
  $script:CFG_EXPECTED_FINGERPRINT_PREFIX = ''

  $seenKeys = @{}
  $lineno = 0
  $lines = Get-Content -LiteralPath $Path

  foreach ($rawline in $lines) {
    $lineno++
    # Strip a single trailing CR (CRLF line endings accepted).
    $line = $rawline -replace "`r$", ''

    if ($line -eq '' -or $line.StartsWith('#')) { continue }

    if ($line.Contains('$(') -or $line.Contains('`')) {
      [Console]::Error.WriteLine("error: ${Path}:${lineno}: command substitution syntax not allowed")
      return $false
    }

    if ($line -match '[\x00-\x1F\x7F]') {
      [Console]::Error.WriteLine("error: ${Path}:${lineno}: control character in line")
      return $false
    }

    if ($line -notmatch '=') {
      [Console]::Error.WriteLine("error: ${Path}:${lineno}: malformed line (expected KEY=VALUE): $line")
      return $false
    }

    $idx = $line.IndexOf('=')
    $key = $line.Substring(0, $idx)
    $value = $line.Substring($idx + 1)

    if (-not $key) {
      [Console]::Error.WriteLine("error: ${Path}:${lineno}: malformed line (empty key): $line")
      return $false
    }

    if ($script:AtkConfigKeys -notcontains $key) {
      [Console]::Error.WriteLine("error: ${Path}:${lineno}: unknown config key: $key")
      return $false
    }

    if ($seenKeys.ContainsKey($key)) {
      [Console]::Error.WriteLine("error: ${Path}:${lineno}: duplicate config key: $key")
      return $false
    }
    $seenKeys[$key] = $true

    if ($value -eq '' -or $value -match '[^A-Za-z0-9._:/\-]') {
      [Console]::Error.WriteLine("error: ${Path}:${lineno}: malformed value $key (allowed: A-Za-z0-9._:/-, non-empty): $value")
      return $false
    }

    switch ($key) {
      'DEVICE_GUID' { $script:CFG_DEVICE_GUID = $value }
      'DEVICE_SERIAL' { $script:CFG_DEVICE_SERIAL = $value }
      'MODEL_TAG' { $script:CFG_MODEL_TAG = $value }
      'EXPECTED_MANUFACTURER' { $script:CFG_EXPECTED_MANUFACTURER = $value }
      'EXPECTED_MODEL' { $script:CFG_EXPECTED_MODEL = $value }
      'EXPECTED_FINGERPRINT_PREFIX' { $script:CFG_EXPECTED_FINGERPRINT_PREFIX = $value }
    }
  }

  return $true
}

# Test-only accessor: module-scoped $script:CFG_* variables are private to
# this module (Import-Module does not expose them), unlike bash where
# sourcing common.sh puts $CFG_* directly into the caller's shell. Unit
# tests need to assert on parsed config values, so expose a read-only
# snapshot.
function Get-AtkCfgSnapshot {
  return [PSCustomObject]@{
    DEVICE_GUID                 = $script:CFG_DEVICE_GUID
    DEVICE_SERIAL                = $script:CFG_DEVICE_SERIAL
    MODEL_TAG                    = $script:CFG_MODEL_TAG
    EXPECTED_MANUFACTURER        = $script:CFG_EXPECTED_MANUFACTURER
    EXPECTED_MODEL               = $script:CFG_EXPECTED_MODEL
    EXPECTED_FINGERPRINT_PREFIX  = $script:CFG_EXPECTED_FINGERPRINT_PREFIX
  }
}

# ---------------------------------------------------------------------------
# JSON helpers
# ---------------------------------------------------------------------------

# atk_json_escape equivalent.
function ConvertTo-AtkJsonEscape {
  param([string]$Value)
  if ($null -eq $Value) { $Value = '' }
  $s = $Value.Replace('\', '\\')
  $s = $s.Replace('"', '\"')
  $s = $s.Replace("`t", '\t')
  $s = $s -replace "`r`n", '\n'
  $s = $s -replace "`n", '\n'
  $s = $s -replace "`r", '\n'
  return $s
}

# atk_emit_json equivalent. Prints exactly one JSON document to stdout.
function Write-AtkJson {
  param(
    [string]$Command,
    [bool]$Ok = $true,
    [string]$Fragment = ''
  )
  $escCmd = ConvertTo-AtkJsonEscape $Command
  $okStr = 'false'
  if ($Ok) { $okStr = 'true' }
  if ($Fragment) {
    Write-Output ('{{"schema_version":"1.0","ok":{0},"command":"{1}",{2}}}' -f $okStr, $escCmd, $Fragment)
  } else {
    Write-Output ('{{"schema_version":"1.0","ok":{0},"command":"{1}"}}' -f $okStr, $escCmd)
  }
}

# atk_die equivalent. Reports an error (JSON error object on stdout when
# -Json, else "error: <ERR_CODE>: <message>" on stderr) and ALWAYS exits
# with $Code. Never returns.
function Stop-Atk {
  param(
    [Parameter(Mandatory = $true)][int]$Code,
    [Parameter(Mandatory = $true)][string]$ErrCode,
    [Parameter(Mandatory = $true)][string]$Message,
    [bool]$Json = $false
  )
  if ($Json) {
    $escCode = ConvertTo-AtkJsonEscape $ErrCode
    $escMsg = ConvertTo-AtkJsonEscape $Message
    Write-Output ('{{"schema_version":"1.0","ok":false,"error":{{"code":"{0}","message":"{1}","retryable":false,"suggested_actions":[]}}}}' -f $escCode, $escMsg)
  } else {
    [Console]::Error.WriteLine("error: ${ErrCode}: ${Message}")
  }
  exit $Code
}

# ---------------------------------------------------------------------------
# Input validation
# ---------------------------------------------------------------------------

# atk_valid_package equivalent: two-or-more dot-separated [A-Za-z0-9_]+ segments.
function Test-AtkPackageName {
  param([string]$Name = '')
  if (-not $Name) { return $false }
  return [bool]($Name -cmatch '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$')
}

# atk_valid_profile equivalent: ^[A-Za-z0-9_-]+$ (profile names are spliced
# unvalidated into config/cache file paths, so this guards path traversal).
function Test-AtkProfileName {
  param([string]$Name = '')
  if (-not $Name) { return $false }
  return [bool]($Name -cmatch '^[A-Za-z0-9_-]+$')
}

# ---------------------------------------------------------------------------
# Common CLI flags
# ---------------------------------------------------------------------------

# atk_common_flags equivalent. Parses shared flags out of $Argv, returning a
# PSCustomObject with: Help Version Json Quiet Verbose NoColor Yes DryRun
# Force (bool) Profile Serial Config Timeout (string) Args (string[] leftover).
function Read-AtkCommonFlags {
  param([string[]]$Argv = @())

  $jsonDefault = $false
  if ($env:ATK_JSON -eq '1') { $jsonDefault = $true }
  $yesDefault = $false
  if ($env:ATK_YES -eq '1') { $yesDefault = $true }

  $flags = [ordered]@{
    Help     = $false
    Version  = $false
    Json     = $jsonDefault
    Quiet    = $false
    Verbose  = $false
    NoColor  = $false
    Yes      = $yesDefault
    DryRun   = $false
    Force    = $false
    Profile  = ''
    Serial   = ''
    Config   = ''
    Timeout  = ''
    Args     = @()
  }

  $i = 0
  $n = $Argv.Count
  while ($i -lt $n) {
    $a = $Argv[$i]
    switch ($a) {
      '--help' { $flags.Help = $true; $i++ }
      '--version' { $flags.Version = $true; $i++ }
      '--profile' {
        $val = ''
        if ($i + 1 -lt $n) { $val = $Argv[$i + 1] }
        $flags.Profile = $val
        if (-not (Test-AtkProfileName $val)) {
          Stop-Atk -Code 2 -ErrCode 'INVALID_PROFILE' -Message "invalid profile name: $val" -Json $flags.Json
        }
        $i += 2
      }
      '--serial' {
        $val = ''
        if ($i + 1 -lt $n) { $val = $Argv[$i + 1] }
        $flags.Serial = $val
        $i += 2
      }
      '--config' {
        $val = ''
        if ($i + 1 -lt $n) { $val = $Argv[$i + 1] }
        $flags.Config = $val
        $i += 2
      }
      '--json' { $flags.Json = $true; $i++ }
      '--quiet' { $flags.Quiet = $true; $i++ }
      '--verbose' { $flags.Verbose = $true; $i++ }
      '--no-color' { $flags.NoColor = $true; $i++ }
      '--timeout' {
        $val = ''
        if ($i + 1 -lt $n) { $val = $Argv[$i + 1] }
        $flags.Timeout = $val
        $i += 2
      }
      '--yes' { $flags.Yes = $true; $i++ }
      '--dry-run' { $flags.DryRun = $true; $i++ }
      '--force' { $flags.Force = $true; $i++ }
      default {
        $flags.Args = @($flags.Args) + $a
        $i++
      }
    }
  }

  return [PSCustomObject]$flags
}

# ---------------------------------------------------------------------------
# Confirmation
# ---------------------------------------------------------------------------

# atk_confirm equivalent.
# -Yes: auto-confirms, returns $true, no prompt.
# stdin is a TTY: prints "<prompt> [y/N]" to stderr, reads an answer;
#   y/yes (case-insensitive) returns $true; else Stop-Atk 7 USER_CANCELLED.
# stdin is NOT a TTY (and -Yes not given): never blocks -- Stop-Atk 8
#   CONFIRMATION_REQUIRED.
function Confirm-Atk {
  param(
    [string]$Prompt = 'Proceed?',
    [bool]$Yes = $false,
    [bool]$Json = $false
  )
  if ($Yes) { return $true }

  if (-not [Console]::IsInputRedirected) {
    [Console]::Error.Write("$Prompt [y/N] ")
    $answer = [Console]::In.ReadLine()
    if ($answer -match '^(y|Y|yes|YES|Yes)$') {
      return $true
    }
    Stop-Atk -Code 7 -ErrCode 'USER_CANCELLED' -Message "confirmation declined: $Prompt" -Json $Json
  } else {
    Stop-Atk -Code 8 -ErrCode 'CONFIRMATION_REQUIRED' -Message "non-interactive stdin: refusing prompt (pass --yes): $Prompt" -Json $Json
  }
}

# Runs adb with the given arguments. Windows PowerShell 5.1 turns redirected
# stderr text of a program into a terminating error when the caller uses
# $ErrorActionPreference = 'Stop', and adb writes normal messages to stderr.
# Callers check the output or $LASTEXITCODE instead.
function Invoke-AtkAdb {
  $ErrorActionPreference = 'Continue'
  $adbPath = Get-AtkAdbPath
  & $adbPath @args
}

# ---------------------------------------------------------------------------
# Identity verification
# ---------------------------------------------------------------------------

# atk_verify_identity equivalent.
# - No configured expectations -> $true trivially.
# - All configured expectations match -> $true.
# - Mismatch, -Strict -> Stop-Atk 4 IDENTITY_MISMATCH.
# - Mismatch, not -Strict -> warns on stderr, returns $false (does not exit).
function Test-AtkIdentity {
  param(
    [Parameter(Mandatory = $true)][string]$Target,
    [bool]$Strict = $false,
    [bool]$Json = $false
  )
  $adb = Get-AtkAdbPath
  $mismatch = $false
  $detail = ''

  $expectedManufacturer = $script:CFG_EXPECTED_MANUFACTURER
  if ($expectedManufacturer) {
    $actual = (((& $adb -s $Target shell getprop ro.product.manufacturer 2>$null) -join "`n") -replace "`r", '').Trim("`n")
    if ($actual -ne $expectedManufacturer) {
      $mismatch = $true
      $detail = "$detail manufacturer(expected=$expectedManufacturer,actual=$actual)"
    }
  }

  $expectedModel = $script:CFG_EXPECTED_MODEL
  if ($expectedModel) {
    $actual = (((& $adb -s $Target shell getprop ro.product.model 2>$null) -join "`n") -replace "`r", '').Trim("`n")
    if ($actual -ne $expectedModel) {
      $mismatch = $true
      $detail = "$detail model(expected=$expectedModel,actual=$actual)"
    }
  }

  $expectedFpPrefix = $script:CFG_EXPECTED_FINGERPRINT_PREFIX
  if ($expectedFpPrefix) {
    $actual = (((& $adb -s $Target shell getprop ro.build.fingerprint 2>$null) -join "`n") -replace "`r", '').Trim("`n")
    if (-not $actual.StartsWith($expectedFpPrefix)) {
      $mismatch = $true
      $detail = "$detail fingerprint(expected_prefix=$expectedFpPrefix,actual=$actual)"
    }
  }

  if ($mismatch) {
    if ($Strict) {
      Stop-Atk -Code 4 -ErrCode 'IDENTITY_MISMATCH' -Message "device identity mismatch:$detail" -Json $Json
    }
    [Console]::Error.WriteLine("warning: device identity mismatch:$detail")
    return $false
  }

  return $true
}

# ---------------------------------------------------------------------------
# Device resolution
# ---------------------------------------------------------------------------

# atk_resolve_device equivalent. Resolves target serial/endpoint per the
# spec's precedence, returning it on success. Exits 3 (DEVICE_NOT_FOUND) via
# Stop-Atk if nothing resolves.
function Import-AtkSelectedConfig {
  # atk_load_config equivalent. Returns $true if a profile or config was
  # loaded, $false if none is selected. Fails closed (exit 2) otherwise.
  param([string]$Profile = '', [string]$ConfigPath = '', [bool]$Json = $false)
  if ($Profile) {
    if (-not (Test-AtkProfileName $Profile)) {
      Stop-Atk -Code 2 -ErrCode 'INVALID_PROFILE' -Message "invalid profile name: $Profile" -Json $Json
    }
    $selFile = Join-Path (Get-AtkConfigDir) "devices\$Profile.conf"
  } else {
    $selFile = Find-AtkConfig -Explicit $ConfigPath
  }
  if (-not $selFile) { return $false }
  if (-not (Parse-AtkConfig -Path $selFile)) {
    Stop-Atk -Code 2 -ErrCode 'INVALID_CONFIG' -Message "cannot use config file: $selFile" -Json $Json
  }
  return $true
}

function Resolve-AtkDevice {
  param(
    [string]$Profile = '',
    [string]$Serial = '',
    [string]$ConfigPath = '',
    [bool]$Json = $false
  )
  $adb = Get-AtkAdbPath

  $profileName = $Profile
  if ($profileName -and -not (Test-AtkProfileName $profileName)) {
    Stop-Atk -Code 2 -ErrCode 'INVALID_PROFILE' -Message "invalid profile name: $profileName" -Json $Json
  }

  $serialVal = ''
  if ($Serial) {
    $serialVal = $Serial
  } elseif ($env:ANDROID_SERIAL) {
    $serialVal = $env:ANDROID_SERIAL
  }

  if (-not $serialVal) {
    if (Import-AtkSelectedConfig -Profile $profileName -ConfigPath $ConfigPath -Json $Json) {
      $serialVal = $script:CFG_DEVICE_SERIAL
      if (-not $serialVal) { $serialVal = $script:CFG_DEVICE_GUID }
    }
  }

  if (-not $serialVal) {
    $devicesOut = @(& $adb devices -l 2>$null)
    $devLines = @()
    foreach ($line in $devicesOut) {
      $parts = [regex]::Split($line.Trim(), '\s+')
      if ($parts.Count -ge 2 -and $parts[1] -eq 'device') { $devLines += , $parts }
    }
    if ($devLines.Count -eq 1) {
      $serialVal = $devLines[0][0]
    } elseif ($devLines.Count -gt 1 -and -not $script:CFG_DEVICE_GUID) {
      Stop-Atk -Code 3 -ErrCode 'AMBIGUOUS_DEVICE' -Message "$($devLines.Count) devices are connected; choose one with --serial or --profile" -Json $Json
    }
  }

  if (-not $serialVal) {
    $mdnsOut = @(& $adb mdns services 2>$null)
    $guid = $script:CFG_DEVICE_GUID
    $candidate = $null
    foreach ($line in $mdnsOut) {
      $parts = [regex]::Split($line.Trim(), '\s+')
      if ($parts.Count -ge 3 -and $parts[1] -eq '_adb-tls-connect._tcp') {
        if ($guid) {
          if ($parts[0] -eq $guid) { $candidate = $parts[2]; break }
        } elseif ($candidate -and $candidate -ne $parts[2]) {
          Stop-Atk -Code 3 -ErrCode 'AMBIGUOUS_DEVICE' -Message 'more than one wireless device found; choose one with --serial or --profile' -Json $Json
        } else {
          $candidate = $parts[2]
        }
      }
    }
    if ($candidate) {
      & $adb connect $candidate 2>$null 1>$null
      if (Test-AtkIdentity -Target $candidate -Strict $false -Json $false) { $serialVal = $candidate }
    }
  }

  if (-not $serialVal) {
    $cacheKey = 'default'
    if ($profileName) { $cacheKey = $profileName }
    $cacheFile = Join-Path (Get-AtkCacheDir) "$cacheKey.endpoint"
    if (Test-Path -LiteralPath $cacheFile -PathType Leaf) {
      $cachedLine = (Get-Content -LiteralPath $cacheFile -TotalCount 1)
      if ($cachedLine) {
        $cachedEp = ($cachedLine -split "`t")[0]
        if ($cachedEp) {
          & $adb connect $cachedEp 2>$null 1>$null
          if (Test-AtkIdentity -Target $cachedEp -Strict $false -Json $false) {
            $serialVal = $cachedEp
          }
        }
      }
    }
  }

  if (-not $serialVal) {
    Stop-Atk -Code 3 -ErrCode 'DEVICE_NOT_FOUND' -Message 'no device resolved (checked --serial, $ANDROID_SERIAL, profile, config, connected devices, mdns, cache)' -Json $Json
  }

  $cacheKey = 'default'
  if ($profileName) { $cacheKey = $profileName }
  $cacheFile = Join-Path (Get-AtkCacheDir) "$cacheKey.endpoint"
  $idHash = [Math]::Abs($serialVal.GetHashCode())
  Set-Content -LiteralPath $cacheFile -Value "$serialVal`t$idHash" -NoNewline

  return $serialVal
}

# ---------------------------------------------------------------------------
# Config writing (setup.ps1)
# ---------------------------------------------------------------------------

# Write-AtkConfig equivalent of atk_write_config. Writes an adb-toolkit
# device.conf file at -Path containing exactly the given KEY=VALUE pairs
# from -Pairs (an ordered/regular hashtable or [ordered]@{} literal).
#
# - Keys are restricted to $script:AtkConfigKeys (the same allowlist
#   Parse-AtkConfig enforces). An unknown key aborts the write entirely
#   (returns $false, nothing written) rather than silently dropping it.
# - A key with an empty/$null value is skipped (no line written).
# - The destination's parent directory is created if needed.
# - No POSIX chmod equivalent is required on Windows (NTFS ACLs are out of
#   scope per the task brief); the file is still created fresh (Force)
#   rather than appended to.
function Write-AtkConfig {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Pairs
  )

  foreach ($key in $Pairs.Keys) {
    if ($script:AtkConfigKeys -notcontains $key) {
      [Console]::Error.WriteLine("error: Write-AtkConfig: unknown config key: $key")
      return $false
    }
  }

  $destDir = Split-Path -Parent $Path
  if ($destDir -and -not (Test-Path -LiteralPath $destDir)) {
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
  }

  $lines = @()
  foreach ($key in $script:AtkConfigKeys) {
    if ($Pairs.Contains($key)) {
      $value = $Pairs[$key]
      if ($value) { $lines += "$key=$value" }
    }
  }

  if ($lines.Count -gt 0) {
    Set-Content -LiteralPath $Path -Value ($lines -join "`n") -NoNewline
  } else {
    Set-Content -LiteralPath $Path -Value '' -NoNewline
  }

  return $true
}

Export-ModuleMember -Function `
  Get-AtkRoot, Get-AtkHomeDir, Get-AtkAdbPath, Get-AtkConfigDir, Get-AtkCacheDir, Find-AtkConfig, `
  Parse-AtkConfig, Get-AtkCfgSnapshot, ConvertTo-AtkJsonEscape, Write-AtkJson, Stop-Atk, `
  Test-AtkPackageName, Test-AtkProfileName, Read-AtkCommonFlags, Confirm-Atk, `
  Test-AtkIdentity, Import-AtkSelectedConfig, Resolve-AtkDevice, Invoke-AtkAdb, Test-AtkIsMacOS, Write-AtkConfig
