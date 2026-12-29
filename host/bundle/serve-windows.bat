@echo off
cd /d %~dp0chatbot
py -m baremetalmind_host.cli --serve
pause
