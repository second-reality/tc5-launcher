@echo off
rem Starts the launcher GUI. ExecutionPolicy Bypass is needed to run the unsigned scripts.
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0launcher.ps1"
