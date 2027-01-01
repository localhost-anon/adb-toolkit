# adb-connect [common-flags] [--strict] -- resolve + (optionally, strictly)
# verify the target device; prints its endpoint on stdout, or a JSON device
# object with --json. Exit codes: 0 ok, 2 usage, 3 device not found,
# 4 identity mismatch (only when --strict and expectations configured).
#
# PowerShell twin of bin/adb-connect. PS 5.1-compatible syntax required.

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\Common.psm1') -Force

function Show-Usage {
  Write-Output 'usage: adb-connect [--strict] [common-flags]'
  Write-Output '  --strict   fail (exit 4) instead of warning on identity mismatch'
}

$flags = Read-AtkCommonFlags -Argv $args

if ($flags.Help) { Show-Usage; exit 0 }
if ($flags.Version) { Write-Output 'adb-toolkit 0.1.0'; exit 0 }

$strict = $false
$extra = @()
foreach ($a in $flags.Args) {
  if ($a -eq '--strict') { $strict = $true } else { $extra += $a }
}
if ($extra.Count -gt 0) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "adb-connect takes no positional arguments: $($extra -join ' ')" -Json $flags.Json
}

Import-AtkSelectedConfig -Profile $flags.Profile -ConfigPath $flags.Config -Json $flags.Json | Out-Null

$serial = Resolve-AtkDevice -Profile $flags.Profile -Serial $flags.Serial -ConfigPath $flags.Config -Json $flags.Json

Test-AtkIdentity -Target $serial -Strict $strict -Json $flags.Json | Out-Null

$manufacturer = (((Invoke-AtkAdb -s $serial shell getprop ro.product.manufacturer 2>$null) -join "`n") -replace "`r", '').Trim("`n")
$model = (((Invoke-AtkAdb -s $serial shell getprop ro.product.model 2>$null) -join "`n") -replace "`r", '').Trim("`n")
$androidVersion = (((Invoke-AtkAdb -s $serial shell getprop ro.build.version.release 2>$null) -join "`n") -replace "`r", '').Trim("`n")

if ($flags.Json) {
  $frag = '"result":{{"serial":"{0}","endpoint":"{1}","manufacturer":"{2}","model":"{3}","android_version":"{4}"}}' -f `
    (ConvertTo-AtkJsonEscape $serial), (ConvertTo-AtkJsonEscape $serial), (ConvertTo-AtkJsonEscape $manufacturer), `
    (ConvertTo-AtkJsonEscape $model), (ConvertTo-AtkJsonEscape $androidVersion)
  Write-AtkJson -Command 'connect' -Ok $true -Fragment $frag
} else {
  if (-not $flags.Quiet) {
    [Console]::Error.WriteLine("connected: $serial ($manufacturer $model, Android $androidVersion)")
  }
  Write-Output $serial
}
exit 0
