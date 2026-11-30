@echo off
rem Starts the launcher GUI in its own PowerShell window and closes this one.
rem ExecutionPolicy Bypass is needed to run the unsigned scripts.
start "" powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0launcher.ps1"
exit
