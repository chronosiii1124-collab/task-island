@echo off
cd /d "%~dp0"
where py >nul 2>nul
if errorlevel 1 (python -X utf8 build.py) else (py -3 -X utf8 build.py)
set "result=%errorlevel%"
if not "%result%"=="0" echo Build failed. Check Python 3.10+ and .NET 10 SDK.
pause
exit /b %result%
