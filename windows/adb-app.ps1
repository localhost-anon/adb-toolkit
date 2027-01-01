# adb-app <launch|stop|info|list> [package] [common-flags] -- manage/query
# apps on the resolved device. Exit codes: 0 ok, 2 usage, 3 device not found.
#
# PowerShell twin of bin/adb-app. PS 5.1-compatible syntax required.

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\Common.psm1') -Force

function Show-Usage {
  Write-Output 'usage: adb-app <launch|stop|info> <package> [common-flags]'
  Write-Output '       adb-app list [common-flags]'
}

$flags = Read-AtkCommonFlags -Argv $args

if ($flags.Help) { Show-Usage; exit 0 }
if ($flags.Version) { Write-Output 'adb-toolkit 0.1.0'; exit 0 }

$sub = ''
if ($flags.Args.Count -gt 0) { $sub = $flags.Args[0] }
$pkg = ''
if ($flags.Args.Count -gt 1) { $pkg = $flags.Args[1] }

switch ($sub) {
  { $_ -eq 'launch' -or $_ -eq 'stop' -or $_ -eq 'info' } {
    if (-not $pkg) {
      Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "adb-app $sub requires a package argument" -Json $flags.Json
    }
    if (-not (Test-AtkPackageName $pkg)) {
      Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "invalid package name: $pkg" -Json $flags.Json
    }
  }
  'list' { }
  '' {
    Stop-Atk -Code 2 -ErrCode 'USAGE' -Message 'adb-app requires a subcommand: launch|stop|info|list' -Json $flags.Json
  }
  default {
    Stop-Atk -Code 2 -ErrCode 'USAGE' -Message "unknown adb-app subcommand: $sub" -Json $flags.Json
  }
}

if ($flags.Args.Count -gt 2) {
  Stop-Atk -Code 2 -ErrCode 'USAGE' -Message 'adb-app: too many arguments' -Json $flags.Json
}

$serial = Resolve-AtkDevice -Profile $flags.Profile -Serial $flags.Serial -ConfigPath $flags.Config -Json $flags.Json

switch ($sub) {
  'launch' {
    Invoke-AtkAdb -s $serial shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 2>$null 1>$null
    if ($flags.Json) {
      $frag = '"result":{{"action":"launch","package":"{0}","serial":"{1}"}}' -f (ConvertTo-AtkJsonEscape $pkg), (ConvertTo-AtkJsonEscape $serial)
      Write-AtkJson -Command 'app' -Ok $true -Fragment $frag
    } else {
      Write-Output "launched: $pkg"
    }
  }
  'stop' {
    Invoke-AtkAdb -s $serial shell am force-stop $pkg 2>$null 1>$null
    if ($flags.Json) {
      $frag = '"result":{{"action":"stop","package":"{0}","serial":"{1}"}}' -f (ConvertTo-AtkJsonEscape $pkg), (ConvertTo-AtkJsonEscape $serial)
      Write-AtkJson -Command 'app' -Ok $true -Fragment $frag
    } else {
      Write-Output "stopped: $pkg"
    }
  }
  'info' {
    $dump = ((Invoke-AtkAdb -s $serial shell dumpsys package $pkg 2>$null) -join "`n")
    $versionName = ''
    foreach ($line in ($dump -split "`n")) {
      if ($line -match 'versionName=') {
        $versionName = $line.Trim()
        break
      }
    }
    if ($flags.Json) {
      $frag = '"result":{{"action":"info","package":"{0}","serial":"{1}","details":"{2}"}}' -f `
        (ConvertTo-AtkJsonEscape $pkg), (ConvertTo-AtkJsonEscape $serial), (ConvertTo-AtkJsonEscape $versionName)
      Write-AtkJson -Command 'app' -Ok $true -Fragment $frag
    } else {
      Write-Output $versionName
    }
  }
  'list' {
    $raw = @(Invoke-AtkAdb -s $serial shell pm list packages -3 2>$null)
    $pkgs = @()
    foreach ($line in $raw) {
      $pkgs += ($line -replace '^package:', '')
    }
    if ($flags.Json) {
      $items = @()
      foreach ($p in $pkgs) {
        if (-not $p) { continue }
        $items += ('"' + (ConvertTo-AtkJsonEscape $p) + '"')
      }
      $frag = '"result":{{"action":"list","serial":"{0}","packages":[{1}]}}' -f (ConvertTo-AtkJsonEscape $serial), ($items -join ',')
      Write-AtkJson -Command 'app' -Ok $true -Fragment $frag
    } else {
      foreach ($p in $pkgs) {
        if (-not $p) { continue }
        Write-Output $p
      }
    }
  }
}
exit 0
