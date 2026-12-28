@echo off
setlocal DisableDelayedExpansion
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0launcher\mdsp.ps1"
set "rc=%errorlevel%"
if not "%rc%"=="0" pause
exit /b %rc%
