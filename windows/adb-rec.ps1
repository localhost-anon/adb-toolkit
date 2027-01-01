# adb-rec [--seconds N] [--bit-rate N] [--size WxH] [--outfile PATH]
# [common-flags] -- record the device screen remotely, pull it locally, and
# delete the remote copy on success.
# Exit codes: 0 ok, 2 usage, 3 device not found, 5 adb failure (pull
# failed; remote file left in place).
#
# PowerShell twin of bin/adb-rec. PS 5.1-compatible syntax required.

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\Common.psm1') -Force

function Show-Usage {
  Write-Output 'usage: adb-rec [--seconds N] [--bit-rate N] [--size WxH] [--outfile PATH] [common-flags]'
  Write-Output '  --seconds N    recording duration, 1-180 (default: 10)'
  Write-Output '  --bit-rate N   bits per second passed to screenrecord (default: 4000000)'
  Write-Output '  --size WxH     recording resolution passed to screenrecord (e.g. 1280x720)'
  Write-Output '  --outfile PATH local path to write the mp4 to (default: ./recording.mp4)'
}

$flags = Read-AtkCommonFlags -Argv $args

if ($flags.Help) { Show-Usage; exit 0 }
if ($flags.Version) { Write-Output 'adb-toolkit 0.1.0'; exit 0 }

$seconds = '10'
$bitRate = '4000000'
$size = ''
$outfile = 'recording.mp4'
$extra = @()
$mode = ''

foreach ($a in $flags.Args) {
  if ($mode) {
    switch ($mode) {
      'seconds' { $seconds = $a }
      'bit_rate' { $bitRate = $a }
      'size' { $size = $a }
      'outfile' { $outfile = $a }
    }
    $mode = ''
    continue
  }
  switch -Regex ($a) {
    '^--seconds$' { $mode = 'seconds' }
    '^--seconds=' { $seconds = $a.Substring(10) }
    '^--bit-rate$' { $mode = 'bit_rate' }
    '^--bit-rate=' { $bitRate = $a.Substring(11) }
    '^--size$' { $mode = 'size' }
    '^--size=' { $size = $a.Substring(7) }
    '^--outfile$' { $mode = 'outfile' }
    '^--outfile=' { $outfile = $a.Substring(10) }
    default { $extra += $a }
  }
}
if ($mode) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "$mode requires a value" -Json $flags.Json
}
if ($extra.Count -gt 0) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "adb-rec: unexpected argument(s): $($extra -join ' ')" -Json $flags.Json
}

if ($seconds -notmatch '^[0-9]+$') {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "--seconds must be a positive integer: $seconds" -Json $flags.Json
}
$secondsInt = [int]$seconds
if ($secondsInt -lt 1 -or $secondsInt -gt 180) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "--seconds must be between 1 and 180: $seconds" -Json $flags.Json
}

if ($bitRate -notmatch '^[0-9]+$') {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "--bit-rate must be a positive integer: $bitRate" -Json $flags.Json
}

if ($size) {
  if ($size -notmatch '^[0-9]+x[0-9]+$') {
    Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "--size must match WxH: $size" -Json $flags.Json
  }
}

$serial = Resolve-AtkDevice -Profile $flags.Profile -Serial $flags.Serial -ConfigPath $flags.Config -Json $flags.Json

$remote = '/sdcard/atk-rec-' + [System.Diagnostics.Process]::GetCurrentProcess().Id + '-' + (Get-Random) + '.mp4'
$sizeFlag = ''
if ($size) { $sizeFlag = "--size $size " }
$remoteCmd = "screenrecord --bit-rate $bitRate ${sizeFlag}--time-limit $secondsInt $remote"

# Run screenrecord as a single FOREGROUND blocking `adb shell` invocation so
# it actually records: the previous approach started it in the background
# on-device and echoed back its pid, letting that shell invocation exit
# immediately -- which orphans the remote screenrecord process. On real
# devices the orphan is SIGHUP'd and dies, producing a silent 0-byte
# recording. screenrecord self-terminates at --time-limit, so no manual
# sleep+kill of a backgrounded pid is needed on the happy path.
#
# Interruption-safety: mirrors bash's `trap cleanup_int INT TERM`. On
# Ctrl+C (CancelKeyPress) we cancel the default terminate-the-process
# behavior and instead send a *separate* adb invocation telling the
# remote screenrecord to stop gracefully (SIGINT), which finalizes the
# mp4 container so the partial recording is still pullable, then let the
# original foreground `adb shell` invocation finish on its own.
$cancelHandler = [ConsoleCancelEventHandler]{
  param($sender, $e)
  $e.Cancel = $true
  Invoke-AtkAdb -s $serial shell pkill -INT screenrecord 2>$null 1>$null
}
[Console]::add_CancelKeyPress($cancelHandler)
try {
  Invoke-AtkAdb -s $serial shell $remoteCmd 2>$null 1>$null
} finally {
  [Console]::remove_CancelKeyPress($cancelHandler)
}

Invoke-AtkAdb -s $serial pull $remote $outfile 2>$null 1>$null
if ($LASTEXITCODE -ne 0) {
  Stop-Atk -Code 5 -ErrCode 'ADB_FAILURE' -Message "failed to pull recording from device: $remote" -Json $flags.Json
}

# Second half of the bug: a pull can "succeed" (adb exits 0) while writing
# an empty local file -- e.g. screenrecord failed on-device (exit 218
# UNASSIGNED_LAYER_STACK when the screen is off) and never produced any
# remote bytes. Never report ok:true for that.
$outfileItem = Get-Item -LiteralPath $outfile -ErrorAction SilentlyContinue
if (-not $outfileItem -or $outfileItem.Length -le 0) {
  Remove-Item -LiteralPath $outfile -ErrorAction SilentlyContinue
  Stop-Atk -Code 5 -ErrCode 'ADB_FAILURE' -Message 'recording failed (empty file -- is the screen on?)' -Json $flags.Json
}

Invoke-AtkAdb -s $serial shell rm $remote 2>$null 1>$null

if ($flags.Json) {
  $frag = '"result":{{"serial":"{0}","outfile":"{1}","seconds":{2},"size":"{3}"}}' -f `
    (ConvertTo-AtkJsonEscape $serial), (ConvertTo-AtkJsonEscape $outfile), $secondsInt, (ConvertTo-AtkJsonEscape $size)
  Write-AtkJson -Command 'rec' -Ok $true -Fragment $frag
} else {
  Write-Output "saved: $outfile"
}
exit 0
