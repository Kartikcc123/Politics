@echo off
chcp 65001 >nul
title Voter CRM - Fast Missing Parts + Parivardhan/Vilopan Sync
color 0A
echo ============================================================
echo   Voter CRM - 1-Click Missing Parts + Parivardhan/Vilopan Sync
echo ============================================================
echo.
echo   Yeh tool 2 kaam apne-aap karega:
echo     Phase 1: 11 bade adhure bhag (24,221,142,307,216,241,254,276,267,271,34)
echo              ke sabhi 3,530+ chhute matdata wapas load karega.
echo     Phase 2: Sabhi 315 PDFs se Parivardhan (+) aur Vilopan (-)
echo              tezi se live VPS database me sync karega.
echo.
echo   * Aapka koi bhi Mobile Number, Jati, ya Manual Photo NAHI hatega!
echo ============================================================
echo.
cd /d "%~dp0backend\python"
python fast_supplement_sync.py --interactive-login --base-url https://politics.mathxmedia.tech
echo.
pause
