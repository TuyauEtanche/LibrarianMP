@echo off
rem Usage: start-py-bridge.bat "<game>\Librarian\Binaries\Win64\Mods\LibrarianMP"
title LibrarianMP python bridge (stand-in for the blocked bridge exe)
if "%~1"=="" (echo Pass the Mods\LibrarianMP folder of your game as the first argument. & pause & exit /b 1)
python -u "%~dp0py_bridge.py" "%~1"
pause
