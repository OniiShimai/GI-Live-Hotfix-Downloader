@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo 设置热更数据的下载目录（会记住，之后双击主脚本就用这个目录）
echo 例：E:\热更新   或   G:\热更新   （只输 G: 也行，会自动补 \热更新）
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0下载-移动端全量-多线程.ps1" -SetPath
echo.
pause