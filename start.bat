@echo off
chcp 65001 >nul
cd /d "%~dp0"
where.exe pwsh.exe >nul 2>&1
if errorlevel 1 (
    echo 找不到 PowerShell 7。請安裝 PowerShell 7 並將 pwsh 加入 PATH，再重新啟動。
    pause
    exit /b 1
)
pwsh.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0studio.ps1"
if errorlevel 1 pause
