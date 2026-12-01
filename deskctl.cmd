@echo off
rem deskctl for Windows: runs the Python deskctl next to this file (Python 3.9+).
setlocal
set PYTHONUTF8=1
where py >nul 2>nul
if %ERRORLEVEL%==0 (
  py -3 "%~dp0deskctl" %*
) else (
  python "%~dp0deskctl" %*
)
exit /b %ERRORLEVEL%
