#!/bin/bash
# Temporary: tries repairs on the real app, on Macs where launchd refuses to launch its service.
[[ "${GITHUB_ACTIONS:-}" == true ]] || exit 1
app="$PWD/.build/localGPT Home.app"; run="$app/Contents/MacOS/localGPT Home"
label=com.localgpt.home.server; job="gui/$(id -u)/$label"
ls="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
up() { for _ in $(seq $(($1 * 2))); do curl -fs http://127.0.0.1:8470/api/state >/dev/null && return 0; sleep .5; done; return 1; }
state() { launchctl print "$job" 2>&1 | grep -E "job state|last exit"| tr -s '\t\n' ' '; echo; }
fresh() { security delete-generic-password -s localGPT.home.v1 >/dev/null 2>&1; rm -rf "$HOME/Library/Application Support/localGPT Home"; }
kind="nothing first"; [[ $(($1 % 2)) == 0 ]] && { kind="announced first"; "$ls" -f "$app"; }
open "$app"; up 40 || echo "app did not answer"
[[ $(($1 % 2)) == 0 ]] && "$ls" -f "$app"
osascript -e 'quit app "localGPT Home"'; for _ in $(seq 30); do up 1 || break; sleep 1; done
"$run" --background on
up 3 && { echo "RESULT good | $kind"; exit 0; }
echo "RESULT BAD | $kind"; state
step() { if up 8; then echo "FIXED BY $1"; fi; state; }
again() { "$run" --background off; for _ in 1 2 3; do sleep 1; done; }
echo "== process"; again; "$run" --background on & sleep 9; step "a new process"; wait
echo "== announce"; again; "$ls" -u "$app"; "$ls" -f "$app"; sleep 3; "$run" --background on & sleep 9; step "announcing"; wait
echo "== opened"; again; defaults write com.localgpt.home runsInBackground -bool true; open "$app"; sleep 12; step "the opened app"; osascript -e 'quit app "localGPT Home"'; defaults delete com.localgpt.home runsInBackground
echo "== daemon"; again; sudo killall backgroundtaskmanagementd smd; sleep 4; "$run" --background on & sleep 9; step "new system processes"; wait
echo "== copy"; again; ditto "$app" "/Applications/localGPT Home.app"; "/Applications/localGPT Home.app/Contents/MacOS/localGPT Home" --background on & sleep 9; step "a copy in Applications"; wait
"/Applications/localGPT Home.app/Contents/MacOS/localGPT Home" --background off; rm -rf "/Applications/localGPT Home.app"
echo "== classic"; again; mkdir -p ~/Library/LaunchAgents; f=~/Library/LaunchAgents/$label.plist
cat > "$f" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>$label</string><key>ProgramArguments</key><array><string>$run</string><string>--serve</string></array><key>RunAtLoad</key><true/></dict></plist>
P
launchctl bootstrap "gui/$(id -u)" "$f"; step "a classic launch agent"
sudo log show --last 6m --info --debug --style compact --predicate 'process IN {"backgroundtaskmanagementd","smd","lsd"} AND eventMessage CONTAINS "localgpt.home"' | grep -vE "BTMConfig" | cut -c1-600 | head -120
