@echo off
rem Builds dist\CambodiaCannonball.exe. Double-click it, or run "build.bat nopause" from a script.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\build_exe.ps1"
set RESULT=%ERRORLEVEL%
echo.
if not "%RESULT%"=="0" echo The build failed. The message above says why.
if /i not "%~1"=="nopause" pause
exit /b %RESULT%
