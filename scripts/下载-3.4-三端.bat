@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo 3.4 专用：三端全量热更（走社区镜像），默认仅中文语音
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0下载-3.4-三端.ps1"
echo.
pause
