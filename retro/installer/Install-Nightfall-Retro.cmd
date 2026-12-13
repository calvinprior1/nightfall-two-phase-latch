@echo off
title Nightfall with TV Set and 90s Room
set "PY=%LOCALAPPDATA%\Programs\Python\Python312\python.exe"
if not exist "%PY%" set "PY=py"
"%PY%" "%~dp0Install-Nightfall-Retro.py"
