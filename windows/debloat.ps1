# debloat.ps1 <plan|apply|status|history|show|restore> [list|tx-id] [common-flags]
# -- transaction-based, reversible debloat via `pm disable-user`/`pm enable`.
# Exit codes: 0 ok, 2 usage, 3 device not found, 4 identity mismatch,
# 6 partial success, 7 user cancelled, 8 confirmation required.
#
# PowerShell twin of debloat/debloat.sh. PS 5.1-compatible syntax required.
#
# Transactions are written as TSV files at
#   <cache>/state/<profile-or-serial-hash>/<UTC-timestamp>.tsv
# line 1: "# tx_id=... timestamp=... profile=... serial_hash=...
#          manufacturer=... model=... android_version=... fingerprint=...
#          user=... list_name=... list_sha256=..." (single line, key=value
#          tokens, space separated)
# line 2+: package<TAB>state_before<TAB>action<TAB>result

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\Common.psm1') -Force

function Show-Usage {
  Write-Output 'usage: debloat.ps1 plan <list> [common-flags]'
  Write-Output '       debloat.ps1 apply <list> [common-flags] [--dry-run] [--yes]'
  Write-Output '       debloat.ps1 status <list> [common-flags]'
  Write-Output '       debloat.ps1 history [common-flags]'
  Write-Output '       debloat.ps1 show <tx-id> [common-flags]'
  Write-Output '       debloat.ps1 restore <latest|tx-id> [common-flags] [--yes] [--force]'
}

# --- helpers ---------------------------------------------------------------

# Test-DebloatListName -- lists are addressed as "<vendor>/<skin>/<name>"
# (e.g. samsung/oneui/safe), resolved to debloat/lists/<name>.txt. Rejects
# anything that could escape that directory or isn't a plain relative path.
function Test-DebloatListName {
  param([string]$Name = '')
  if (-not $Name) { return $false }
  if ($Name.StartsWith('/') -or $Name.EndsWith('/') -or $Name.Contains('..') -or $Name.Contains('//')) {
    return $false
  }
  return [bool]($Name -cmatch '^[A-Za-z0-9_/-]+$')
}

function Get-DebloatSha256File {
  param([string]$Path)
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# Get-DebloatPkgState <pkg> -- returns enabled|disabled|absent using the
# $script:DebloatDisabledSet / $script:DebloatEnabledSet gathered once per run.
function Get-DebloatPkgState {
  param([string]$Pkg)
  if ($script:DebloatDisabledSet -contains $Pkg) { return 'disabled' }
  if ($script:DebloatEnabledSet -contains $Pkg) { return 'enabled' }
  return 'absent'
}

function Get-DebloatStateKey {
  param([string]$SerialHash, [string]$ProfileName)
  if ($ProfileName) { return $ProfileName }
  return $SerialHash
}

# Get-AtkSerialHashStable -- reimplements the POSIX `cksum` CRC algorithm
# (non-reflected CRC-32, polynomial 0x04c11db7, length appended
# little-endian byte-at-a-time, final one's-complement) so the serial_hash
# recorded in transaction files/state-dir names is byte-identical to bash's
# `printf '%s' "$serial" | cksum | awk '{print $1}'`. This is REQUIRED, not
# cosmetic: conformance fixtures seed pre_files under
# state/<serial_hash>/<tx_id>.tsv using the bash-computed hash, and restore
# must resolve the same directory on both implementations.
$script:DebloatCksumTable = $null
function Get-AtkCksumTable {
  if ($script:DebloatCksumTable) { return $script:DebloatCksumTable }
  $poly = [uint32]0x04c11db7
  $tab = New-Object 'uint32[]' 256
  for ($i = 0; $i -lt 256; $i++) {
    [uint32]$c = [uint32]$i -shl 24
    for ($j = 0; $j -lt 8; $j++) {
      if ($c -band 0x80000000) {
        $c = ([uint32]($c -shl 1)) -bxor $poly
      } else {
        $c = [uint32]($c -shl 1)
      }
    }
    $tab[$i] = $c
  }
  $script:DebloatCksumTable = $tab
  return $tab
}

function Get-AtkSerialHashStable {
  param([string]$Value)
  $tab = Get-AtkCksumTable
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($Value)
  [uint32]$crc = 0
  foreach ($b in $bytes) {
    $idx = (($crc -shr 24) -bxor $b) -band 0xFF
    $crc = ([uint32]($crc -shl 8)) -bxor $tab[$idx]
  }
  $len = $bytes.Length
  while ($len -ne 0) {
    $c = [byte]($len -band 0xff)
    $idx = (($crc -shr 24) -bxor $c) -band 0xFF
    $crc = ([uint32]($crc -shl 8)) -bxor $tab[$idx]
    $len = $len -shr 8
  }
  $crc = -bnot $crc
  return [string]([uint32]$crc)
}

# --- argument parsing --------------------------------------------------

$flags = Read-AtkCommonFlags -Argv $args

if ($flags.Help) { Show-Usage; exit 0 }
if ($flags.Version) { Write-Output 'adb-toolkit 0.1.0'; exit 0 }

$sub = ''
if ($flags.Args.Count -gt 0) { $sub = $flags.Args[0] }
$argVal = ''
if ($flags.Args.Count -gt 1) { $argVal = $flags.Args[1] }

switch ($sub) {
  { $_ -eq 'plan' -or $_ -eq 'apply' -or $_ -eq 'status' } {
    if (-not $argVal) {
      Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "debloat $sub requires a list name" -Json $flags.Json
    }
    if (-not (Test-DebloatListName $argVal)) {
      Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "invalid list name: $argVal" -Json $flags.Json
    }
  }
  'show' {
    if (-not $argVal) {
      Stop-Atk -Code 2 -ErrCode 'USAGE' -Message 'debloat show requires a tx-id' -Json $flags.Json
    }
  }
  'restore' {
    if (-not $argVal) {
      Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "debloat restore requires 'latest' or a tx-id" -Json $flags.Json
    }
  }
  'history' { }
  '' {
    Stop-Atk -Code 2 -ErrCode 'USAGE' -Message 'debloat requires a subcommand: plan|apply|status|history|show|restore' -Json $flags.Json
  }
  default {
    Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "unknown debloat subcommand: $sub" -Json $flags.Json
  }
}

if ($flags.Args.Count -gt 2) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message 'debloat: too many arguments' -Json $flags.Json
}

# --- list loading (plan/apply/status) ---------------------------------------

$listFile = ''
$listSha256 = ''
$packages = @()
if ($sub -eq 'plan' -or $sub -eq 'apply' -or $sub -eq 'status') {
  $listFile = Join-Path (Get-AtkRoot) "debloat\lists\$($argVal -replace '/', '\').txt"
  if (-not (Test-Path -LiteralPath $listFile -PathType Leaf)) {
    Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "list not found: $argVal" -Json $flags.Json
  }
  $listSha256 = Get-DebloatSha256File $listFile
  foreach ($rawline in (Get-Content -LiteralPath $listFile)) {
    $line = $rawline -replace "`r$", ''
    if ($line -eq '' -or $line.StartsWith('#')) { continue }
    if (Test-AtkPackageName $line) { $packages += $line }
  }
}

# A device property as one safe header token. The device controls this text,
# so it must not be able to add tokens or lines.
function Get-DebloatProp {
  param([string]$Name)
  $value = ((Invoke-AtkAdb -s $serial shell getprop $Name 2>$null) -join "`n") -replace "`r", ''
  return ($value.Trim("`n") -replace '[\s\p{Cc}]', '_')
}

# --- device resolution (every subcommand needs a resolved endpoint, except
# `show`, which only reads a transaction file by id) -------------------------

$serial = ''
$serialHash = ''
$stateDir = ''
if ($sub -ne 'show') {
  Import-AtkSelectedConfig -Profile $flags.Profile -ConfigPath $flags.Config -Json $flags.Json | Out-Null
  $serial = Resolve-AtkDevice -Profile $flags.Profile -Serial $flags.Serial -ConfigPath $flags.Config -Json $flags.Json
  $serialHash = Get-AtkSerialHashStable $serial
  # Commands that change packages must never run on an unexpected device.
  if ($sub -eq 'apply' -or $sub -eq 'restore') {
    Test-AtkIdentity -Target $serial -Strict (-not $flags.Force) -Json $flags.Json | Out-Null
  }
  $stateKey = Get-DebloatStateKey -SerialHash $serialHash -ProfileName $flags.Profile
  $stateDir = Join-Path (Join-Path (Get-AtkCacheDir) 'state') $stateKey
}


function Read-DebloatPmSet {
  $disabledRaw = @(Invoke-AtkAdb -s $serial shell pm list packages -d 2>$null)
  $enabledRaw = @(Invoke-AtkAdb -s $serial shell pm list packages -e 2>$null)
  $script:DebloatDisabledSet = @($disabledRaw | ForEach-Object { ($_ -replace '^package:', '') -replace "`r", '' } | Where-Object { $_ })
  $script:DebloatEnabledSet = @($enabledRaw | ForEach-Object { ($_ -replace '^package:', '') -replace "`r", '' } | Where-Object { $_ })
}

# --- plan / status (read-only) ----------------------------------------------

if ($sub -eq 'plan' -or $sub -eq 'status') {
  Read-DebloatPmSet

  $items = @()
  $human = ''
  foreach ($pkg in $packages) {
    if (-not $pkg) { continue }
    $state = Get-DebloatPkgState $pkg
    $disposition = switch ($state) {
      'disabled' { 'already_disabled' }
      'absent' { 'absent' }
      'enabled' { 'will_disable' }
    }
    $escPkg = ConvertTo-AtkJsonEscape $pkg
    $items += ('{{"package":"{0}","state_before":"{1}","disposition":"{2}"}}' -f $escPkg, $state, $disposition)
    $human += "${pkg}: ${disposition}`n"
  }

  if ($flags.Json) {
    $frag = '"result":{{"action":"{0}","list_name":"{1}","list_sha256":"{2}","serial":"{3}","packages":[{4}]}}' -f `
      $sub, (ConvertTo-AtkJsonEscape $argVal), (ConvertTo-AtkJsonEscape $listSha256), (ConvertTo-AtkJsonEscape $serial), ($items -join ',')
    Write-AtkJson -Command 'debloat' -Ok $true -Fragment $frag
  } else {
    Write-Output $human.TrimEnd("`n")
  }
  exit 0
}

# --- apply -------------------------------------------------------------

if ($sub -eq 'apply') {
  Read-DebloatPmSet

  $willDisableCount = 0
  $rows = @()
  foreach ($pkg in $packages) {
    if (-not $pkg) { continue }
    $state = Get-DebloatPkgState $pkg
    $action = ''
    $result = ''
    switch ($state) {
      'disabled' { $action = 'skip'; $result = 'already_disabled' }
      'absent' { $action = 'skip'; $result = 'absent' }
      'enabled' { $action = 'disable'; $result = 'pending'; $willDisableCount++ }
    }
    $rows += [PSCustomObject]@{ Pkg = $pkg; State = $state; Action = $action; Result = $result }
  }

  if ($flags.DryRun) {
    if ($flags.Json) {
      $frag = '"result":{{"action":"apply","dry_run":true,"list_name":"{0}","list_sha256":"{1}","serial":"{2}","will_disable_count":{3}}}' -f `
        (ConvertTo-AtkJsonEscape $argVal), (ConvertTo-AtkJsonEscape $listSha256), (ConvertTo-AtkJsonEscape $serial), $willDisableCount
      Write-AtkJson -Command 'debloat' -Ok $true -Fragment $frag
    } else {
      Write-Output "dry-run: would disable $willDisableCount package(s) from $argVal"
    }
    exit 0
  }

  Confirm-Atk -Prompt "Disable $willDisableCount package(s) from list $argVal?" -Yes $flags.Yes -Json $flags.Json | Out-Null

  $manufacturer = Get-DebloatProp 'ro.product.manufacturer'
  $model = Get-DebloatProp 'ro.product.model'
  $androidVersion = Get-DebloatProp 'ro.build.version.release'
  $fingerprint = Get-DebloatProp 'ro.build.fingerprint'

  $txId = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
  New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
  $txFile = Join-Path $stateDir "$txId.tsv"
  $profileTok = if ($flags.Profile) { $flags.Profile } else { '' }
  $header = "# tx_id=$txId timestamp=$txId profile=$profileTok serial_hash=$serialHash manufacturer=$manufacturer model=$model android_version=$androidVersion fingerprint=$fingerprint user=0 list_name=$argVal list_sha256=$listSha256"

  # Phase 1: pre-mutation write (disable rows are "pending").
  $lines = @($header)
  foreach ($r in $rows) { $lines += "$($r.Pkg)`t$($r.State)`t$($r.Action)`t$($r.Result)" }
  Set-Content -LiteralPath $txFile -Value ($lines -join "`n") -NoNewline
  Add-Content -LiteralPath $txFile -Value ''

  $failCount = 0
  $successCount = 0
  $finalRows = @()
  $items = @()
  foreach ($r in $rows) {
    $pkg = $r.Pkg; $state = $r.State; $action = $r.Action; $result = $r.Result
    if ($action -eq 'disable') {
      $out = ((Invoke-AtkAdb -s $serial shell pm disable-user --user 0 $pkg 2>&1) -join "`n")
      if ($out -like '*new state: disabled-user*') {
        $result = 'ok'
        $successCount++
      } else {
        $result = 'fail'
        $failCount++
      }
    }
    $finalRows += "$pkg`t$state`t$action`t$result"
    $escPkg = ConvertTo-AtkJsonEscape $pkg
    $items += ('{{"package":"{0}","state_before":"{1}","action":"{2}","result":"{3}"}}' -f $escPkg, $state, $action, $result)
  }

  # Phase 2: final rewrite with actual results.
  $lines2 = @($header) + $finalRows
  Set-Content -LiteralPath $txFile -Value ($lines2 -join "`n") -NoNewline
  Add-Content -LiteralPath $txFile -Value ''

  $stateChanged = if ($successCount -gt 0) { 'true' } else { 'false' }

  if ($flags.Json) {
    $frag = '"result":{{"action":"apply","list_name":"{0}","list_sha256":"{1}","serial":"{2}","tx_id":"{3}","state_changed":{4},"packages":[{5}]}}' -f `
      (ConvertTo-AtkJsonEscape $argVal), (ConvertTo-AtkJsonEscape $listSha256), (ConvertTo-AtkJsonEscape $serial), (ConvertTo-AtkJsonEscape $txId), $stateChanged, ($items -join ',')
    if ($failCount -gt 0) {
      Write-AtkJson -Command 'debloat' -Ok $false -Fragment $frag
    } else {
      Write-AtkJson -Command 'debloat' -Ok $true -Fragment $frag
    }
  } else {
    foreach ($fr in $finalRows) { Write-Output $fr }
    Write-Output "transaction: $txId"
  }

  if ($failCount -gt 0) { exit 6 }
  exit 0
}

# --- history -----------------------------------------------------------

if ($sub -eq 'history') {
  $txIds = @()
  if (Test-Path -LiteralPath $stateDir -PathType Container) {
    $txIds = @(Get-ChildItem -LiteralPath $stateDir -Filter '*.tsv' -File | ForEach-Object { $_.BaseName } | Sort-Object -Descending)
  }
  if ($flags.Json) {
    $items = @()
    foreach ($tx in $txIds) {
      $esc = ConvertTo-AtkJsonEscape $tx
      $items += ('"' + $esc + '"')
    }
    $frag = '"result":{{"action":"history","transactions":[{0}]}}' -f ($items -join ',')
    Write-AtkJson -Command 'debloat' -Ok $true -Fragment $frag
  } else {
    foreach ($tx in $txIds) { Write-Output $tx }
  }
  exit 0
}

# --- show ----------------------------------------------------------------

if ($sub -eq 'show') {
  $txId = $argVal
  $stateRoot = Join-Path (Get-AtkCacheDir) 'state'
  $txFile = ''
  if (Test-Path -LiteralPath $stateRoot -PathType Container) {
    $found = Get-ChildItem -LiteralPath $stateRoot -Filter "$txId.tsv" -File -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $txFile = $found.FullName }
  }
  if (-not $txFile -or -not (Test-Path -LiteralPath $txFile -PathType Leaf)) {
    Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "transaction not found: $txId" -Json $flags.Json
  }
  $content = (Get-Content -LiteralPath $txFile -Raw)
  if ($flags.Json) {
    $frag = '"result":{{"action":"show","tx_id":"{0}","content":"{1}"}}' -f (ConvertTo-AtkJsonEscape $txId), (ConvertTo-AtkJsonEscape $content)
    Write-AtkJson -Command 'debloat' -Ok $true -Fragment $frag
  } else {
    Write-Output $content
  }
  exit 0
}

# --- restore ---------------------------------------------------------------

if ($sub -eq 'restore') {
  $txId = ''
  $txFile = ''
  if ($argVal -eq 'latest') {
    if (Test-Path -LiteralPath $stateDir -PathType Container) {
      $latest = Get-ChildItem -LiteralPath $stateDir -Filter '*.tsv' -File | Sort-Object Name -Descending | Select-Object -First 1
      if ($latest) { $txId = $latest.BaseName }
    }
    if (-not $txId) {
      Stop-Atk -Code 2 -ErrCode 'USAGE' -Message 'no transactions found to restore' -Json $flags.Json
    }
    $txFile = Join-Path $stateDir "$txId.tsv"
  } else {
    $txId = $argVal
    $stateRoot = Join-Path (Get-AtkCacheDir) 'state'
    if (Test-Path -LiteralPath $stateRoot -PathType Container) {
      $found = Get-ChildItem -LiteralPath $stateRoot -Filter "$txId.tsv" -File -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($found) { $txFile = $found.FullName }
    }
    if (-not $txFile -or -not (Test-Path -LiteralPath $txFile -PathType Leaf)) {
      Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "transaction not found: $txId" -Json $flags.Json
    }
  }

  $headerLine = (Get-Content -LiteralPath $txFile -TotalCount 1)
  $recordedHash = ''
  $recordedManufacturer = ''
  $recordedModel = ''
  foreach ($tok in ($headerLine -split ' ')) {
    if (-not $recordedHash -and $tok.StartsWith('serial_hash=')) { $recordedHash = $tok.Substring('serial_hash='.Length) }
    if (-not $recordedManufacturer -and $tok.StartsWith('manufacturer=')) { $recordedManufacturer = $tok.Substring('manufacturer='.Length) }
    if (-not $recordedModel -and $tok.StartsWith('model=')) { $recordedModel = $tok.Substring('model='.Length) }
  }

  if (-not $flags.Force) {
    if ($recordedHash -ne $serialHash) {
      Stop-Atk -Code 4 -ErrCode 'IDENTITY_MISMATCH' -Message "device changed since apply (recorded=$recordedHash, current=$serialHash); pass --force to override" -Json $flags.Json
    }
    # The hash covers the endpoint. An address can move to another device.
    if ($recordedManufacturer -and $recordedManufacturer -ne (Get-DebloatProp 'ro.product.manufacturer')) {
      Stop-Atk -Code 4 -ErrCode 'IDENTITY_MISMATCH' -Message 'device manufacturer changed since apply; pass --force to override' -Json $flags.Json
    }
    if ($recordedModel -and $recordedModel -ne (Get-DebloatProp 'ro.product.model')) {
      Stop-Atk -Code 4 -ErrCode 'IDENTITY_MISMATCH' -Message 'device model changed since apply; pass --force to override' -Json $flags.Json
    }
  }

  $allLines = @(Get-Content -LiteralPath $txFile)
  $dataLines = @()
  if ($allLines.Count -gt 1) { $dataLines = $allLines[1..($allLines.Count - 1)] }

  $toRestore = @()
  foreach ($dl in $dataLines) {
    if (-not $dl) { continue }
    $parts = $dl -split "`t"
    if ($parts.Count -lt 2) { continue }
    $pkg = $parts[0]; $state = $parts[1]
    # `adb shell` passes this to a shell on the device: names only.
    if (-not (Test-AtkPackageName $pkg)) {
      Stop-Atk -Code 2 -ErrCode 'INVALID_TRANSACTION' -Message "invalid package name in transaction $txId" -Json $flags.Json
    }
    if ($state -eq 'enabled') { $toRestore += $pkg }
  }
  $restoreCount = $toRestore.Count

  if ($flags.DryRun) {
    if ($flags.Json) {
      $frag = '"result":{{"action":"restore","dry_run":true,"tx_id":"{0}","restore_count":{1}}}' -f (ConvertTo-AtkJsonEscape $txId), $restoreCount
      Write-AtkJson -Command 'debloat' -Ok $true -Fragment $frag
    } else {
      Write-Output "dry-run: would enable $restoreCount package(s) from transaction $txId"
    }
    exit 0
  }

  Confirm-Atk -Prompt "Restore $restoreCount package(s) from transaction $txId?" -Yes $flags.Yes -Json $flags.Json | Out-Null

  $failCount = 0
  $items = @()
  foreach ($pkg in $toRestore) {
    if (-not $pkg) { continue }
    $out = ((Invoke-AtkAdb -s $serial shell pm enable --user 0 $pkg 2>&1) -join "`n")
    if ($out -like '*new state: enabled*') {
      $result = 'ok'
    } else {
      $result = 'fail'
      $failCount++
    }
    $escPkg = ConvertTo-AtkJsonEscape $pkg
    $items += ('{{"package":"{0}","action":"enable","result":"{1}"}}' -f $escPkg, $result)
  }

  if ($flags.Json) {
    $frag = '"result":{{"action":"restore","tx_id":"{0}","serial":"{1}","packages":[{2}]}}' -f (ConvertTo-AtkJsonEscape $txId), (ConvertTo-AtkJsonEscape $serial), ($items -join ',')
    if ($failCount -gt 0) {
      Write-AtkJson -Command 'debloat' -Ok $false -Fragment $frag
    } else {
      Write-AtkJson -Command 'debloat' -Ok $true -Fragment $frag
    }
  } else {
    Write-Output "restored from transaction: $txId"
  }

  if ($failCount -gt 0) { exit 6 }
  exit 0
}
