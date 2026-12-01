@echo off
rem Installs ReadAloud for the current user (no admin). Double-click to run.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install.ps1" %*
if "%~1"=="" pause
