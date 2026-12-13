@echo off
title Nightfall setup - step 1: PC
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File \"%~dp0pc-setup\NightfallSmooth.ps1\" -Mode install -Report \"%~dp0pc-setup\report.txt\"'"
