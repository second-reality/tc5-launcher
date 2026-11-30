@echo off
rem Starts the launcher GUI and closes this window. The PowerShell console is hidden,
rem only the GUI stays. conhost.exe forces the classic console, which can be hidden (Windows
rem Terminal, the Windows 11 default, ignores -WindowStyle Hidden).
rem ExecutionPolicy Bypass is needed to run the unsigned scripts.
start "" conhost.exe powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0launcher.ps1"
exit
