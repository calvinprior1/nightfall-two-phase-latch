@echo off
title Nightfall PC setup - check
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0pc-setup\NightfallSmooth.ps1" -Mode status -Report "%~dp0pc-setup\status.txt"
echo.
pause
