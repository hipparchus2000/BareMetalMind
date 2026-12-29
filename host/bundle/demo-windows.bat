@echo off
cd /d %~dp0chatbot
py -m baremetalmind_host.cli --demo
pause
