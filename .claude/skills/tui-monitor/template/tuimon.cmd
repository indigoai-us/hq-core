@echo off
rem Windows launcher for tuimon. See tuimon.py --help.
title tuimon
setlocal
set "HERE=%~dp0"
where py >nul 2>nul
if %errorlevel%==0 (
  py -3 "%HERE%tuimon.py" %*
) else (
  python "%HERE%tuimon.py" %*
)
