@echo off
where pwsh >nul 2>nul
if %ERRORLEVEL% EQU 0 (
  @pwsh -NoProfile -File "%~dp0adb.ps1" %*
) else (
  @powershell -NoProfile -File "%~dp0adb.ps1" %*
)
