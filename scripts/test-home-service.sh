#!/bin/bash
# Checks the background service on a test Mac: it answers with the app closed, comes back after a crash, and turns off.
# It registers a login item and opens localGPT Home's real data folder, so run it only on a Mac without personal data.
set -euo pipefail
[[ "${CI:-}" == true ]] || { echo "This test is for a disposable Mac. Set CI=true to run it anyway."; exit 1; }
cd "$(dirname "$0")/.."
home="$PWD/.build/localGPT Home.app/Contents/MacOS/localGPT Home"
page=http://127.0.0.1:8470/api/state
serving() { lsof -tnP -iTCP:8470 -sTCP:LISTEN || true; }
answers() { curl --retry 40 --retry-delay 1 --retry-connrefused -fsS "$page" | grep -q needsSetup; }
silent() { for _ in $(seq 30); do [[ -z "$(serving)" ]] && return; sleep 1; done; echo "Still running"; return 1; }

osascript -e 'quit app "localGPT Home"' || pkill -f "localGPT Home" || true
silent
trap '"$home" --background off || true; log show --last 5m --predicate "eventMessage CONTAINS \"com.localgpt.home\"" --style compact | tail -n 30 || true' ERR
"$home" --background on
answers
first="$(serving)"
ps -o args= -p "$first" | grep -- --serve
"$home" --background check
echo "Answering with the app closed, and the app recognizes it."

kill -9 "$first"
sleep 2
answers
second="$(serving)"
[[ -n "$second" && "$second" != "$first" ]]
echo "Back after a crash."

"$home" --background off
silent
sleep 12
[[ -z "$(serving)" ]]
echo "Off, and it stays off."
