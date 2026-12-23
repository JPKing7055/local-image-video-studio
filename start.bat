@echo off
setlocal
cd /d "%~dp0"
where.exe pwsh.exe >nul 2>&1
if errorlevel 1 (
    powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0missing-pwsh.ps1"
    pause >nul
    exit /b 1
)
pwsh.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0studio.ps1"
if errorlevel 1 (
    pause
    exit /b 1
)
