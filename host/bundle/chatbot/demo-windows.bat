@echo off
cd /d %~dp0
py -m baremetalmind_host.cli --demo
pause
