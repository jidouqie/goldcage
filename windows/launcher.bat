@echo off
chcp 65001 >nul
rem GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
rem 双击无黑窗启动 GoldCage 可视化控制面板，并在桌面与开始菜单安装独立窗口应用「GoldCage」
if "%~1"=="" (
  start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0..\launcher\server.ps1"
  exit /b 0
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\launcher\server.ps1" %*
if errorlevel 1 pause
