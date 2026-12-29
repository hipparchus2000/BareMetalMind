#!/bin/sh
cd "$(dirname "$0")"
exec python3 -m baremetalmind_host.cli --serve
