@echo off
rem 双击配置 Windows 宿主机 SSH 通道（hostrun，需要管理员权限）
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0hostrun-setup.ps1" %*
if errorlevel 1 pause
