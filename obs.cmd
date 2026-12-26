@echo off
rem obs [folder]         Claude Code with the live view above it (in the user folder it lets you choose one)
rem obs watch [options]  only the live view, for a session that runs elsewhere
rem obs report [options] the numbers
rem obs statusline       use the status line in Claude Code
rem obs uninstall        take the look, the status line and the saved numbers away
if /i "%~1"=="report" goto report
if /i "%~1"=="watch" goto watch
if /i "%~1"=="statusline" goto statusline
if /i "%~1"=="uninstall" goto uninstall
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0obs-start.ps1" %*
if errorlevel 1 pause
exit /b
:watch
start "" wt -w new --maximized -p obs --title obs powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0obs-live.ps1" %2 %3 %4 %5 %6 %7
exit /b
:report
start "" wt -w new --maximized -p obs --title "obs report" powershell -NoProfile -ExecutionPolicy Bypass -NoExit -File "%~dp0obs.ps1" %2 %3 %4 %5 %6 %7
exit /b
:statusline
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -StatusLine
exit /b
:uninstall
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Uninstall
