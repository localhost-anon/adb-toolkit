# tests/powershell/Common.Tests.ps1 -- unit tests for windows/lib/Common.psm1.
#
# Dot-sourced by tests/powershell/run.ps1, which has already imported
# Common.psm1 and defines Assert-Eq/Assert-Ne/Assert-True/Assert-Contains,
# Invoke-AtkIsolated, $script:RepoRoot and $script:ModulePath. Every function
# here named Test_* is discovered and run by run.ps1 (in definition order).
#
# Mirrors tests/bash/common.test.sh one-for-one. Tests that exercise a code
# path ending in Stop-Atk (which calls `exit`) run that path in a CHILD pwsh
# process via Invoke-AtkIsolated, never in-process, or they would terminate
# the whole test run.

function New-AtkTestTmpHome {
  $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('atkhome-' + [System.Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $dir -Force | Out-Null
  return $dir
}

function New-AtkTempFile {
  $path = Join-Path ([System.IO.Path]::GetTempPath()) ('atkcfg-' + [System.Guid]::NewGuid().ToString('N') + '.tmp')
  New-Item -ItemType File -Path $path -Force | Out-Null
  return $path
}

# ---------------------------------------------------------------------------
# Parse-AtkConfig
# ---------------------------------------------------------------------------

function Test_ParseConfigValid {
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value @'
DEVICE_GUID=adb-TESTGUID-abcdef
DEVICE_SERIAL=192.168.1.50:40001
MODEL_TAG=model:TestModel
EXPECTED_MANUFACTURER=TestCorp
EXPECTED_MODEL=TestModel
EXPECTED_FINGERPRINT_PREFIX=testcorp/test
'@
  $ok = Parse-AtkConfig -Path $cfg
  if ($ok) { Assert-Eq 0 0 'valid config parses ok' } else { Assert-Eq 0 1 'valid config parses ok' }
  $snap = Get-AtkCfgSnapshot
  Assert-Eq 'adb-TESTGUID-abcdef' $snap.DEVICE_GUID 'CFG_DEVICE_GUID set'
  Assert-Eq '192.168.1.50:40001' $snap.DEVICE_SERIAL 'CFG_DEVICE_SERIAL set'
  Assert-Eq 'TestModel' $snap.EXPECTED_MODEL 'CFG_EXPECTED_MODEL set'
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_ParseConfigUnknownKey {
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "DEVICE_GUID=abc`nNOT_A_REAL_KEY=xyz`n"
  $ok = Parse-AtkConfig -Path $cfg 2>$null
  if ($ok) { Assert-Eq 0 1 'unknown key -> failure' } else { Assert-Eq 0 0 'unknown key -> failure' }
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_ParseConfigDuplicateKey {
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "DEVICE_GUID=abc`nDEVICE_GUID=def`n"
  $ok = Parse-AtkConfig -Path $cfg 2>$null
  if ($ok) { Assert-Eq 0 1 'duplicate key -> failure' } else { Assert-Eq 0 0 'duplicate key -> failure' }
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_ParseConfigCommandSubstitutionDollarParen {
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value ('DEVICE_GUID=$(whoami)' + "`n")
  $ok = Parse-AtkConfig -Path $cfg 2>$null
  if ($ok) { Assert-Eq 0 1 '$(...) command substitution -> failure' } else { Assert-Eq 0 0 '$(...) command substitution -> failure' }
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_ParseConfigBacktick {
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value ('DEVICE_GUID=`whoami`' + "`n")
  $ok = Parse-AtkConfig -Path $cfg 2>$null
  if ($ok) { Assert-Eq 0 1 'backtick substitution -> failure' } else { Assert-Eq 0 0 'backtick substitution -> failure' }
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_ParseConfigControlChar {
  $cfg = New-AtkTempFile
  $bytes = [System.Text.Encoding]::ASCII.GetBytes("DEVICE_GUID=abc") + [byte]1 + [System.Text.Encoding]::ASCII.GetBytes("def`n")
  [System.IO.File]::WriteAllBytes($cfg, $bytes)
  $ok = Parse-AtkConfig -Path $cfg 2>$null
  if ($ok) { Assert-Eq 0 1 'control char -> failure' } else { Assert-Eq 0 0 'control char -> failure' }
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_ParseConfigMalformedLine {
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "this line has no equals sign`n"
  $ok = Parse-AtkConfig -Path $cfg 2>$null
  if ($ok) { Assert-Eq 0 1 "malformed line (no '=') -> failure" } else { Assert-Eq 0 0 "malformed line (no '=') -> failure" }
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_ParseConfigCrlfAcceptedAndStripped {
  $cfg = New-AtkTempFile
  [System.IO.File]::WriteAllText($cfg, "DEVICE_GUID=abc123`r`nDEVICE_SERIAL=192.168.1.50:40001`r`n")
  $ok = Parse-AtkConfig -Path $cfg 2>$null
  if ($ok) { Assert-Eq 0 0 'CRLF line endings accepted' } else { Assert-Eq 0 1 'CRLF line endings accepted' }
  $snap = Get-AtkCfgSnapshot
  Assert-Eq 'abc123' $snap.DEVICE_GUID 'CRLF stripped from parsed value'
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Test-AtkPackageName
# ---------------------------------------------------------------------------

function Test_ValidPackageAccept {
  $r = Test-AtkPackageName 'com.foo.bar'
  if ($r) { Assert-Eq 0 0 'com.foo.bar is a valid package name' } else { Assert-Eq 0 1 'com.foo.bar is a valid package name' }
}

function Test_ValidPackageRejectNoDot {
  $r = Test-AtkPackageName 'com'
  if (-not $r) { Assert-Eq 0 0 "'com' (no dot) is rejected" } else { Assert-Eq 0 1 "'com' (no dot) is rejected" }
}

function Test_ValidPackageRejectEmptySegment {
  $r = Test-AtkPackageName 'com..b'
  if (-not $r) { Assert-Eq 0 0 "'com..b' (empty segment) is rejected" } else { Assert-Eq 0 1 "'com..b' (empty segment) is rejected" }
}

function Test_ValidPackageRejectShellMetachars {
  $r = Test-AtkPackageName 'evil;rm'
  if (-not $r) { Assert-Eq 0 0 "'evil;rm' is rejected" } else { Assert-Eq 0 1 "'evil;rm' is rejected" }
}

# ---------------------------------------------------------------------------
# Confirm-Atk
# ---------------------------------------------------------------------------

function Test_ConfirmNonTtyWithoutYes {
  $cmd = "Import-Module '$($script:ModulePath)' -Force; Confirm-Atk -Prompt 'proceed?'"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{}
  Assert-Eq 8 $r.ExitCode 'Confirm-Atk non-TTY without -Yes -> exit 8'
  Assert-Contains $r.StdErr 'CONFIRMATION_REQUIRED' 'non-TTY confirm mentions CONFIRMATION_REQUIRED'
}

function Test_ConfirmNonTtyWithYes {
  $cmd = "Import-Module '$($script:ModulePath)' -Force; [void](Confirm-Atk -Prompt 'proceed?' -Yes `$true); exit 0"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{}
  Assert-Eq 0 $r.ExitCode 'Confirm-Atk with -Yes auto-confirms (exit 0)'
}

# ---------------------------------------------------------------------------
# ConvertTo-AtkJsonEscape
# ---------------------------------------------------------------------------

function Test_JsonEscapeQuotesAndNewlines {
  $input_ = "He said `"hi`"`nline2"
  $result = ConvertTo-AtkJsonEscape $input_
  $expected = 'He said \"hi\"\nline2'
  Assert-Eq $expected $result 'quotes and newlines escaped'
}

function Test_JsonEscapeBackslash {
  $result = ConvertTo-AtkJsonEscape 'a\b'
  Assert-Eq 'a\\b' $result 'backslash escaped'
}

# ---------------------------------------------------------------------------
# Resolve-AtkDevice (via tests/shim/adb + fixtures)
# ---------------------------------------------------------------------------

function Test_ResolveDeviceOneWireless {
  $tmpHome = New-AtkTestTmpHome
  $cmd = "Import-Module '$($script:ModulePath)' -Force; Resolve-AtkDevice"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME        = $tmpHome
    ADB_FIXTURE = 'one-wireless'
  }
  Assert-Eq 0 $r.ExitCode 'resolve_device with one-wireless fixture -> rc 0'
  Assert-Eq '192.168.1.50:40001' $r.StdOut 'resolve_device returns fixture endpoint'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
}

function Test_ResolveDeviceNoDevices {
  $tmpHome = New-AtkTestTmpHome
  $cmd = "Import-Module '$($script:ModulePath)' -Force; Resolve-AtkDevice | Out-Null"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME        = $tmpHome
    ADB_FIXTURE = 'no-devices'
  }
  Assert-Eq 3 $r.ExitCode 'resolve_device with no-devices fixture -> exit 3'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
}

function Test_ResolveDeviceMdnsOnly {
  $tmpHome = New-AtkTestTmpHome
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "DEVICE_GUID=adb-TESTGUID-abcdef`n"
  $cmd = "Import-Module '$($script:ModulePath)' -Force; [void](Parse-AtkConfig -Path '$cfg'); Resolve-AtkDevice"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME        = $tmpHome
    ADB_FIXTURE = 'mdns-only'
  }
  Assert-Eq 0 $r.ExitCode 'resolve_device via mdns-only fixture -> rc 0'
  Assert-Eq '192.168.1.60:41001' $r.StdOut 'resolve_device returns mdns-discovered endpoint'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Resolve-AtkDevice -- cached-endpoint branch
# ---------------------------------------------------------------------------

function Test_ResolveDeviceCacheUsedWhenIdentityMatches {
  $tmpHome = New-AtkTestTmpHome
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "EXPECTED_MODEL=TestModel`n"
  $shimLog = New-AtkTempFile
  $cmd = @"
Import-Module '$($script:ModulePath)' -Force
[void](Parse-AtkConfig -Path '$cfg')
`$cacheDir = Get-AtkCacheDir
Set-Content -LiteralPath (Join-Path `$cacheDir 'default.endpoint') -NoNewline -Value "192.168.1.50:40001```t0"
Resolve-AtkDevice
"@
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME          = $tmpHome
    ADB_FIXTURE   = 'cached-match'
    ADB_SHIM_LOG  = $shimLog
  }
  Assert-Eq 0 $r.ExitCode 'resolve_device with matching cached identity -> rc 0'
  Assert-Eq '192.168.1.50:40001' $r.StdOut 'resolve_device returns cached endpoint on identity match'
  $logContent = Get-Content -LiteralPath $shimLog -Raw -ErrorAction SilentlyContinue
  Assert-Contains $logContent 'getprop' 'cache-verify branch calls getprop to re-verify identity'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $cfg, $shimLog -Force -ErrorAction SilentlyContinue
}

function Test_ResolveDeviceCacheRejectedWhenIdentityMismatches {
  $tmpHome = New-AtkTestTmpHome
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "EXPECTED_MODEL=TestModel`n"
  $shimLog = New-AtkTempFile
  $cmd = @"
Import-Module '$($script:ModulePath)' -Force
[void](Parse-AtkConfig -Path '$cfg')
`$cacheDir = Get-AtkCacheDir
Set-Content -LiteralPath (Join-Path `$cacheDir 'default.endpoint') -NoNewline -Value "192.168.1.50:40001```t0"
Resolve-AtkDevice | Out-Null
"@
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME          = $tmpHome
    ADB_FIXTURE   = 'wrong-model'
    ADB_SHIM_LOG  = $shimLog
  }
  Assert-Eq 3 $r.ExitCode 'resolve_device with mismatched cached identity -> exit 3 (cache not trusted)'
  $logContent = Get-Content -LiteralPath $shimLog -Raw -ErrorAction SilentlyContinue
  Assert-Contains $logContent 'getprop' 'cache-verify branch calls getprop before rejecting stale cache'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $cfg, $shimLog -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Read-AtkCommonFlags / Resolve-AtkDevice -- profile name validation
# ---------------------------------------------------------------------------

function Test_CommonFlagsProfilePathTraversalRejected {
  $cmd = "Import-Module '$($script:ModulePath)' -Force; Read-AtkCommonFlags -Argv @('--profile','../evil') | Out-Null"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{}
  Assert-Eq 2 $r.ExitCode '--profile ../evil -> exit 2'
  Assert-Contains $r.StdErr 'INVALID_PROFILE' 'path traversal profile mentions INVALID_PROFILE'
}

function Test_CommonFlagsProfileSlashRejected {
  $cmd = "Import-Module '$($script:ModulePath)' -Force; Read-AtkCommonFlags -Argv @('--profile','a/b') | Out-Null"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{}
  Assert-Eq 2 $r.ExitCode '--profile a/b -> exit 2'
  Assert-Contains $r.StdErr 'INVALID_PROFILE' 'slash in profile mentions INVALID_PROFILE'
}

function Test_CommonFlagsProfileValidAccepted {
  $cmd = "Import-Module '$($script:ModulePath)' -Force; Read-AtkCommonFlags -Argv @('--profile','phone-1') | Out-Null; exit 0"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{}
  Assert-Eq 0 $r.ExitCode '--profile phone-1 accepted (rc 0, proceeds to resolution)'
}

function Test_ResolveDeviceDefensiveProfileTraversalRejected {
  $tmpHome = New-AtkTestTmpHome
  $cmd = "Import-Module '$($script:ModulePath)' -Force; Resolve-AtkDevice -Profile '../evil' | Out-Null"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME        = $tmpHome
    ADB_FIXTURE = 'no-devices'
  }
  Assert-Eq 2 $r.ExitCode 'Resolve-AtkDevice defensively rejects ../evil profile -> exit 2'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Test-AtkIdentity
# ---------------------------------------------------------------------------

function Test_VerifyIdentityMatchingPropsStrict {
  $tmpHome = New-AtkTestTmpHome
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "EXPECTED_MANUFACTURER=TestCorp`nEXPECTED_MODEL=TestModel`n"
  $cmd = "Import-Module '$($script:ModulePath)' -Force; [void](Parse-AtkConfig -Path '$cfg'); [void](Test-AtkIdentity -Target '192.168.1.50:40001' -Strict `$true); exit 0"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME        = $tmpHome
    ADB_FIXTURE = 'one-wireless'
  }
  Assert-Eq 0 $r.ExitCode 'Test-AtkIdentity matching props, strict -> rc 0'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_VerifyIdentityMismatchStrictExits4 {
  $tmpHome = New-AtkTestTmpHome
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "EXPECTED_MODEL=OtherModel`n"
  $cmd = "Import-Module '$($script:ModulePath)' -Force; [void](Parse-AtkConfig -Path '$cfg'); [void](Test-AtkIdentity -Target '192.168.1.50:40001' -Strict `$true)"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME        = $tmpHome
    ADB_FIXTURE = 'one-wireless'
  }
  Assert-Eq 4 $r.ExitCode 'Test-AtkIdentity mismatched model, strict -> exit 4'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_VerifyIdentityMismatchNonstrictWarns {
  $tmpHome = New-AtkTestTmpHome
  $cfg = New-AtkTempFile
  Set-Content -LiteralPath $cfg -NoNewline -Value "EXPECTED_MODEL=OtherModel`n"
  $cmd = "Import-Module '$($script:ModulePath)' -Force; [void](Parse-AtkConfig -Path '$cfg'); `$r = Test-AtkIdentity -Target '192.168.1.50:40001' -Strict `$false; if (`$r) { exit 0 } else { exit 1 }"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{
    HOME        = $tmpHome
    ADB_FIXTURE = 'one-wireless'
  }
  Assert-Eq 1 $r.ExitCode 'Test-AtkIdentity mismatched model, non-strict -> rc 1 (does not exit)'
  Assert-Contains $r.StdErr 'warning: device identity mismatch' 'non-strict mismatch warns on stderr'
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue
}

function Test_CacheDirCreated {
  $tmpHome = New-AtkTestTmpHome
  $cmd = "Import-Module '$($script:ModulePath)' -Force; Get-AtkCacheDir"
  $r = Invoke-AtkIsolated -Command $cmd -EnvVars @{ HOME = $tmpHome }
  Assert-Eq 0 $r.ExitCode 'Get-AtkCacheDir ran'
  if (Test-Path -LiteralPath $r.StdOut -PathType Container) {
    Assert-Eq 0 0 'Get-AtkCacheDir created its directory'
  } else {
    Assert-Eq 0 1 'Get-AtkCacheDir created its directory'
  }
  Remove-Item -LiteralPath $tmpHome -Recurse -Force -ErrorAction SilentlyContinue
}
