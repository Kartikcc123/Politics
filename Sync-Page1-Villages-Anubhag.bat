@echo off
chcp 65001 >nul
title Extract Official Page-1 Village & Anubhag from all 315 PDFs
color 0E
echo ============================================================
echo   315 PDFs Page-1 Official Village ^& Anubhag Extractor
echo ============================================================
echo.
echo   Yeh script sabhi 315 PDFs ke Page-1 se:
echo     1) Mukhya Gaav / Shahar ka asli naam
echo     2) Sabhi Anubhagon ki sankhya va asli naam (sectionMap)
echo   nikal kar backend\src\config\pdfPage1Master315.json me save karegi (~35 sec).
echo.
cd /d "%~dp0backend\python"
python extract_page1_master.py
echo.
echo   Ab GitHub par push kar rahe hain...
cd /d "%~dp0"
git add backend\src\config\pdfPage1Master315.json
git commit -m "Add official Page-1 Village and Anubhag master extracted from all 315 PDFs"
git push origin main
echo.
echo   DONE! Ab VPS par 5-second command chala dein.
pause
