#!/bin/sh
cd "$(dirname "$0")/chatbot"
exec python3 -m baremetalmind_host.cli --serve
