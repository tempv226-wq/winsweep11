@echo off
title WinSweep 11 - Safe App Uninstaller
setlocal
cd /d "%~dp0"

:: Request Administrator privileges when needed
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting Administrator privileges...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

if exist "%~dp0WinSweep11.exe" (
    start "" "%~dp0WinSweep11.exe"
) else if exist "%~dp0win11_cleanr_app_no_brave.exe" (
    start "" "%~dp0win11_cleanr_app_no_brave.exe"
) else (
    powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0WinSweep11_App.ps1"
)
exit /b 0
