@echo off
setlocal
title Uninstall LibrarianMP
set "WIN64=%~dp0Librarian\Binaries\Win64"
if not exist "%WIN64%\Librarian-Win64-Shipping.exe" (
  echo This file must sit in the game folder, next to Librarian.exe.
  pause & exit /b 1
)
tasklist /fi "imagename eq Librarian-Win64-Shipping.exe" 2>nul | find /i "Librarian-Win64-Shipping.exe" >nul
if not errorlevel 1 (
  echo Please close the game first, then run this again.
  pause & exit /b 1
)
echo This removes the LibrarianMP multiplayer mod. Your saves are not touched.
choice /c YN /m "Uninstall now"
if errorlevel 2 exit /b 0

taskkill /f /im "LibrarianMP-Bridge-*" >nul 2>&1
rmdir /s /q "%WIN64%\Mods\LibrarianMP" 2>nul
rem The UI pak; LogicMods itself only if nothing else is in it (other Blueprint mods).
set "LOGIC=%~dp0Librarian\Content\Paks\LogicMods"
del /q "%LOGIC%\LibrarianMP.pak" "%LOGIC%\LibrarianMP.utoc" "%LOGIC%\LibrarianMP.ucas" 2>nul
rmdir "%LOGIC%" 2>nul

rem UE4SS (the mod loader) is removed only if nothing else uses it. A UE4SS that came from
rem somewhere else has a Mods\mods.txt or other mods; this package ships neither.
set "OTHER="
if exist "%WIN64%\Mods\mods.txt" set "OTHER=1"
for /d %%D in ("%WIN64%\Mods\*") do set "OTHER=1"
if defined OTHER (
  echo Other UE4SS mods are installed, so UE4SS itself was left in place.
) else (
  del /q "%WIN64%\dwmapi.dll" "%WIN64%\UE4SS.dll" "%WIN64%\UE4SS-settings.ini" "%WIN64%\UE4SS.log" "%WIN64%\UE4SS-LICENSE.txt" 2>nul
  rmdir /s /q "%WIN64%\Mods" 2>nul
  echo UE4SS was removed too.
)
echo.
echo LibrarianMP is uninstalled. The game is back to normal.
del /q "%~dp0LibrarianMP - README.txt" 2>nul
pause
(goto) 2>nul & del "%~f0"
