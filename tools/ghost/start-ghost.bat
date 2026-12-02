@echo off
title LibrarianMP ghost relay (close this window to stop Ghost)
python -u "%~dp0ghost_relay.py" --books --drops
pause
