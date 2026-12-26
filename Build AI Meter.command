#!/bin/bash
# Double-click in Finder: builds, tests, packages and installs AI Meter.
cd "$(dirname "$0")"
chmod +x scripts/build.sh
./scripts/build.sh --install
echo
echo "Log: $(pwd)/build-logs/latest.log"
read -n 1 -s -r -p "Done — press any key to close this window."
