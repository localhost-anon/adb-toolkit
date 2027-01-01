# adb-shot [--outfile PATH] [--force] [common-flags] -- capture a screenshot
# from the resolved device to a local PNG file.
# Exit codes: 0 ok, 2 usage, 3 device not found, 11 local fs failure
# (outfile exists and --force not given).
#
# PowerShell twin of bin/adb-shot. PS 5.1-compatible syntax required.

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\Common.psm1') -Force

function Show-Usage {
  Write-Output 'usage: adb-shot [--outfile PATH] [--force] [common-flags]'
  Write-Output '  --outfile PATH  local path to write the PNG to'
  Write-Output '                  (default: $ADB_TOOLKIT_OUT/shot-YYYYmmdd-HHMMSS.png, or'
  Write-Output '                  ./shot-YYYYmmdd-HHMMSS.png if ADB_TOOLKIT_OUT is unset)'
  Write-Output '  --force         overwrite outfile if it already exists'
}

$flags = Read-AtkCommonFlags -Argv $args

if ($flags.Help) { Show-Usage; exit 0 }
if ($flags.Version) { Write-Output 'adb-toolkit 0.1.0'; exit 0 }

$outfile = ''
$extra = @()
$skipNext = $false
foreach ($a in $flags.Args) {
  if ($skipNext) {
    $outfile = $a
    $skipNext = $false
    continue
  }
  if ($a -eq '--outfile') {
    $skipNext = $true
  } elseif ($a -like '--outfile=*') {
    $outfile = $a.Substring(10)
  } else {
    $extra += $a
  }
}
if ($skipNext) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message '--outfile requires a value' -Json $flags.Json
}
if ($extra.Count -gt 0) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "adb-shot: unexpected argument(s): $($extra -join ' ')" -Json $flags.Json
}
# --force is a common flag ($flags.Force).

if (-not $outfile) {
  $outDir = '.'
  if ($env:ADB_TOOLKIT_OUT) { $outDir = $env:ADB_TOOLKIT_OUT }
  $outfile = Join-Path $outDir ('shot-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.png')
}

if ((Test-Path -LiteralPath $outfile) -and (-not $flags.Force)) {
  Stop-Atk -Code 11 -ErrCode 'LOCAL_FS' -Message "outfile already exists (use --force to overwrite): $outfile" -Json $flags.Json
}

$serial = Resolve-AtkDevice -Profile $flags.Profile -Serial $flags.Serial -ConfigPath $flags.Config -Json $flags.Json
$adb = Get-AtkAdbPath
# ProcessStartInfo also searches the current folder for a bare name. Use a full
# path, so that a planted adb.exe there can never run.
$adbCommand = Get-Command $adb -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $adbCommand) { Stop-Atk -Code 5 -ErrCode 'ADB_FAILURE' -Message "adb not found: $adb" -Json $flags.Json }
$adb = $adbCommand.Path

# Binary-safe capture: `Invoke-AtkAdb ... | Set-Content` (the old approach) reads
# the child's stdout through PowerShell's text pipeline, which mangles
# binary PNG bytes (newline translation, per-line join). Instead drive the
# child process directly and copy its raw StandardOutput.BaseStream to the
# output file byte-for-byte.
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $adb
# Windows PowerShell 5.1 has no ProcessStartInfo.ArgumentList, so build one
# quoted string.
$psi.Arguments = '-s "{0}" exec-out screencap -p' -f ($serial -replace '"', '\"')
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.UseShellExecute = $false

$proc = New-Object System.Diagnostics.Process
$proc.StartInfo = $psi
[void]$proc.Start()

# Drain stderr asynchronously so a full stderr pipe can't deadlock the
# synchronous stdout copy below.
$stderrTask = $proc.StandardError.ReadToEndAsync()

# Resolve against PowerShell's current provider location (not just
# [Environment]::CurrentDirectory, which Set-Location does not reliably
# keep in sync) so relative -outfile paths land where the caller expects.
$outfileFullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($outfile)
$fileStream = [System.IO.File]::Create($outfileFullPath)
try {
  $proc.StandardOutput.BaseStream.CopyTo($fileStream)
} finally {
  $fileStream.Dispose()
}
$proc.WaitForExit()
$null = $stderrTask.GetAwaiter().GetResult()

if ($proc.ExitCode -ne 0) {
  Stop-Atk -Code 5 -ErrCode 'ADB_FAILURE' -Message "screencap failed on device $serial" -Json $flags.Json
}

if ($flags.Json) {
  $frag = '"result":{{"serial":"{0}","outfile":"{1}"}}' -f (ConvertTo-AtkJsonEscape $serial), (ConvertTo-AtkJsonEscape $outfile)
  Write-AtkJson -Command 'shot' -Ok $true -Fragment $frag
} else {
  Write-Output "saved: $outfile"
}
exit 0
