@echo off
setlocal
chcp 65001 >nul
title Karaoke Studio
cd /d "%~dp0"

where uv >nul 2>nul
if errorlevel 1 set "PATH=%USERPROFILE%\.local\bin;%LOCALAPPDATA%\Microsoft\WinGet\Links;%PATH%"
where uv >nul 2>nul
if errorlevel 1 (
  echo Installing uv, please wait...
  winget install --id astral-sh.uv -e --accept-source-agreements --accept-package-agreements
)
where uv >nul 2>nul
if errorlevel 1 (
  echo.
  echo Could not find uv. Close this window and open start.bat again.
  echo If it still fails, install uv from https://docs.astral.sh/uv/
  pause
  exit /b 1
)

echo Preparing. The first run downloads about 3 GB, later runs take a few seconds.
rem YouTube changes often, so yt-dlp is refreshed on every start.
uv sync --no-dev --upgrade-package yt-dlp --upgrade-package yt-dlp-ejs
if errorlevel 1 echo Could not check for updates, using the installed version.
uv run --no-sync python -m karaoke_studio.server
pause
