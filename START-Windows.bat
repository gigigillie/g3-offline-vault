@echo off
rem Starts the Offline Vault. Double-click me.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0system\launch-windows.ps1"
if errorlevel 1 pause
