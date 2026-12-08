@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo 输出固定为 E:\热更新\<版本>_live；语音只下中文；已下载的版本会校验并续传
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0下载-移动端全量-仅中文语音.ps1"
echo.
pause
