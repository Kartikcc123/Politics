@echo off
chcp 65001 >nul
title Voter Phone Book - Desktop Fast PDF Sync Worker
color 0B
echo ============================================================
echo   Voter Phone Book - Desktop Fast PDF Sync Worker (CPU)
echo ============================================================
echo.
echo   1. Neeche apna Admin Email/Mobile aur Password dalein.
echo   2. Login hote hi yeh window chalu rakhein (minimize kar dein).
echo   3. Ab Mobile ya Web App se Folder/PDF Sync shuru karein!
echo ============================================================
echo.
cd /d "%~dp0backend\python"
python desktop_folder_sync.py --watch --interactive-login --base-url https://politics.mathxmedia.tech
echo.
pause
