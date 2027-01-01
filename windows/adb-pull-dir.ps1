# adb-pull-dir <remote-dir> [local-dir] [common-flags] -- pull a whole
# remote directory tree into a timestamped subdirectory of local-dir
# (default: .). ADB-accessible files only, no app-private data, no restore
# path, never deletes remote data.
# Exit codes: 0 ok, 2 usage, 3 device not found, 5 adb failure (pull
# failed), 11 local fs failure (cannot create local directory).
#
# PowerShell twin of bin/adb-pull-dir. PS 5.1-compatible syntax required.

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\Common.psm1') -Force

function Show-Usage {
  Write-Output 'usage: adb-pull-dir <remote-dir> [local-dir] [common-flags]'
  Write-Output '  local-dir  local directory to pull into (default: .); the pull lands in a'
  Write-Output '             timestamped subdirectory: <local-dir>/pulldir-YYYYmmdd-HHMMSS'
}

$flags = Read-AtkCommonFlags -Argv $args

if ($flags.Help) { Show-Usage; exit 0 }
if ($flags.Version) { Write-Output 'adb-toolkit 0.1.0'; exit 0 }

$remote = ''
$localDir = '.'
$extra = @()
$pos = 0
foreach ($a in $flags.Args) {
  if ($a -like '-*') {
    $extra += $a
    continue
  }
  if ($pos -eq 0) {
    $remote = $a
    $pos = 1
  } elseif ($pos -eq 1) {
    $localDir = $a
    $pos = 2
  } else {
    $extra += $a
  }
}
if (-not $remote) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message 'adb-pull-dir requires a remote directory argument' -Json $flags.Json
}
if ($extra.Count -gt 0) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "adb-pull-dir: unexpected argument(s): $($extra -join ' ')" -Json $flags.Json
}

$serial = Resolve-AtkDevice -Profile $flags.Profile -Serial $flags.Serial -ConfigPath $flags.Config -Json $flags.Json

$targetDir = Join-Path $localDir ('pulldir-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
try {
  New-Item -ItemType Directory -Path $targetDir -Force -ErrorAction Stop | Out-Null
} catch {
  Stop-Atk -Code 11 -ErrCode 'LOCAL_FS' -Message "cannot create local dir: $targetDir" -Json $flags.Json
}

$pullOut = (Invoke-AtkAdb -s $serial pull $remote $targetDir 2>&1)
if ($LASTEXITCODE -ne 0) {
  Stop-Atk -Code 5 -ErrCode 'ADB_FAILURE' -Message "pull failed for ${remote}: $($pullOut -join ' ')" -Json $flags.Json
}

$files = @()
if (Test-Path -LiteralPath $targetDir) {
  $files = @(Get-ChildItem -LiteralPath $targetDir -Recurse -File -ErrorAction SilentlyContinue)
}
$fileCount = $files.Count
$bytes = 0
foreach ($f in $files) { $bytes += $f.Length }

if ($flags.Json) {
  $targetDirFwd = $targetDir -replace '\\', '/'
  $frag = '"result":{{"serial":"{0}","remote":"{1}","local_dir":"{2}","file_count":{3},"bytes":{4}}}' -f `
    (ConvertTo-AtkJsonEscape $serial), (ConvertTo-AtkJsonEscape $remote), (ConvertTo-AtkJsonEscape $targetDirFwd), $fileCount, $bytes
  Write-AtkJson -Command 'pulldir' -Ok $true -Fragment $frag
} else {
  Write-Output "pulled: $remote -> $targetDir ($fileCount files, $bytes bytes)"
}
exit 0
