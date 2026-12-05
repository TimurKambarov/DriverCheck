@echo off
rem Double-click to run the read-only driver/software update check.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Check-Updates.ps1"
pause
