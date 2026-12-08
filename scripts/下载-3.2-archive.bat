@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo [3.2] archive.org community backup download
echo       mobile Android + iOS, Chinese voice only, design data
echo       threads = 2, keep original directory layout
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0download-3.2-archive.ps1" %*
echo.
pause