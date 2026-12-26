@echo off
setlocal
cd /d "%~dp0"
set "DOTNET_BUNDLE_EXTRACT_BASE_DIR="
start "" /wait "%~dp0TaskIsland.exe" --startup-check
set "result=%errorlevel%"
echo TaskIsland startup check: %result% (0 = PASS)
pause
exit /b %result%
