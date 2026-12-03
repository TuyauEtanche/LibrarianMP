@echo off
title LibrarianMP Ghost (close this window to stop Ghost)
rem Start start-relay.bat first, and point the mod at it (see README.md).
python -u "%~dp0ghost.py" --books --drops
pause
