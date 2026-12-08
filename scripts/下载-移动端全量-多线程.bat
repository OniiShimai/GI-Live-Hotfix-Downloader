@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo 多线程版：Android+iOS 全量热更，语音只留中文；输出 E:\热更新\<版本>_live
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0下载-移动端全量-多线程.ps1"
echo.
pause
