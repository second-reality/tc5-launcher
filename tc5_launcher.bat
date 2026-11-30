@echo off
set ROOT=%~dp0
start "" powershell -ExecutionPolicy Bypass -WindowStyle Minimized -File "%ROOT%force_guncon.ps1"
start "" powershell -ExecutionPolicy Bypass -WindowStyle Minimized -File "%ROOT%keys.ps1"
start "" /D "%ROOT%TC5\Binaries\Win64" "%ROOT%TC5\Binaries\Win64\TimeCrisisGame-Win64-Shipping.exe" -NOINI -Language=INT -playside=1 -ResX=2560 -ResY=1440
