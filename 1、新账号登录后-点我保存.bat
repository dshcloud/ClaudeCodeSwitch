@echo off
title 保存当前登录的 Claude Code 账号
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0_cc_account.ps1" -Action register
echo.
pause
