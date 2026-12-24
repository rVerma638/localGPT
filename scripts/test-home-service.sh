#!/bin/bash
# Checks the background service on a test Mac: it answers with the app closed, comes back after a crash, and turns off.
# It registers a login item and opens localGPT Home's real data folder, so run it only on a Mac without personal data.
# -E: a failure inside a function is explained too.
set -Eeuo pipefail
[[ "${CI:-}" == true ]] || { echo "This test is for a disposable Mac. Set CI=true to run it anyway."; exit 1; }
cd "$(dirname "$0")/.."
home="$PWD/.build/localGPT Home.app/Contents/MacOS/localGPT Home"
page=http://127.0.0.1:8470/api/state
serving() { lsof -tnP -iTCP:8470 -sTCP:LISTEN || true; }
answers() { curl --retry 40 --retry-delay 1 --retry-connrefused -fsS "$page" | grep -q needsSetup; }
silent() { for _ in $(seq 30); do [[ -z "$(serving)" ]] && return; sleep 1; done; echo "Still running"; return 1; }

explain() {
    trap - ERR
    launchctl print "gui/$(id -u)/com.localgpt.home.server" || true
    pgrep -lf "localGPT Home" || true
    sudo -n log show --last 3m --style compact --predicate 'subsystem == "com.localgpt.home" OR eventMessage CONTAINS "com.localgpt.home" OR process == "localGPT Home"' | tail -n 80 || true
    "$home" --background off || true
}

osascript -e 'quit app "localGPT Home"' || pkill -f "localGPT Home" || true
silent
trap explain ERR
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

for round in 1 2 3; do
    "$home" --background on
    answers
    "$home" --background off
    silent
done
echo "On and off again three times."

# This part deletes the test home and its key, so it runs only on GitHub's Macs.
[[ "${GITHUB_ACTIONS:-}" == true ]] || exit 0
"$home" --background on
answers
# Replace the app under a registered service, as an update does. macOS may then refuse to launch it.
app="$PWD/.build/localGPT Home.app"
plutil -replace CFBundleVersion -string 2 "$app/Contents/Info.plist"
codesign --force --sign - "$app"
# A program signed anew may not read the old key.
security delete-generic-password -s localGPT.home.v1 > /dev/null
kill -9 "$(serving)"
rm -rf "$HOME/Library/Application Support/localGPT Home"
sleep 15
[[ -z "$(serving)" ]]
launchctl print "gui/$(id -u)/com.localgpt.home.server" | grep -E "state =|last exit code"
"$home" --background on
answers
"$home" --background off
silent
echo "Registered again after macOS no longer started it."
