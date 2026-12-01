@echo off
rem Uninstalls ReadAloud. Everything runs on one line after "(goto) 2>nul", which ends the batch
rem context first, so cmd never tries to re-read this file after its folder has been deleted.
cd /d "%TEMP%" & copy /y "%~dp0Uninstall.ps1" "%TEMP%\ReadAloud-Uninstall.ps1" >nul & (goto) 2>nul & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%TEMP%\ReadAloud-Uninstall.ps1" -InstallDir "%~dp0." %* & del "%TEMP%\ReadAloud-Uninstall.ps1" >nul 2>&1 & if "%~1"=="" pause
