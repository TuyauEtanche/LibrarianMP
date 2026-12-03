@echo off
title LibrarianMP local relay
rem The real relay server (relay.exe next to this file) on this PC only, password "ghost".
set LMP_PASSWORD=ghost
set LMP_ADDR=127.0.0.1:7777
set LMP_HEALTH_ADDR=127.0.0.1:7778
"%~dp0relay.exe"
pause
