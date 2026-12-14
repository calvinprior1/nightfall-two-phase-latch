@echo off
title Nightfall Meteor without 3D depth
rem Starts Nightfall Meteor with --no-depth: its 3D depth models are not loaded, which frees
rem roughly 0.6 GB of graphics memory for the game and stops the extra video decoding.
rem Flat games do not use them. Start Meteor the normal way again to get 3D back.
tasklist /FI "IMAGENAME eq nightfall-meteor.exe" 2>nul | find /I "nightfall-meteor.exe" >nul
if not errorlevel 1 (
  echo Nightfall Meteor is still running.
  echo Right-click its icon near the clock, choose Quit, then run this again.
  echo.
  pause
  exit /b 1
)
set "METEOR=%LOCALAPPDATA%\Programs\Nightfall Meteor\nightfall-meteor.exe"
if not exist "%METEOR%" (
  echo Nightfall Meteor was not found at:
  echo   %METEOR%
  echo.
  pause
  exit /b 1
)
start "" "%METEOR%" --no-depth
echo Nightfall Meteor started without 3D depth.
echo Its menu near the clock now shows "AI 3D: off (--no-depth)".
timeout /t 5 >nul
