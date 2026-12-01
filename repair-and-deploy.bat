@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0repair-and-deploy.ps1" %*
