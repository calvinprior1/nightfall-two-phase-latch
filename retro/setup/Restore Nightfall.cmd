@echo off
title Nightfall - restore
set "PY=%LOCALAPPDATA%\Programs\Python\Python312\python.exe"
if not exist "%PY%" set "PY=py"
"%PY%" "%~dp0files\Install-Nightfall-Retro.py" restore
