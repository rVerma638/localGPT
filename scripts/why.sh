#!/bin/bash
# Temporary: finds out why launchd refuses to launch the service on some Macs.
[[ "${GITHUB_ACTIONS:-}" == true ]] || exit 1
app="$PWD/.build/localGPT Home.app"
home="$app/Contents/MacOS/localGPT Home"
job="gui/$(id -u)/com.localgpt.home.server"
ls="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
up() { for _ in $(seq "$1"); do curl -fs http://127.0.0.1:8470/api/state >/dev/null && return 0; sleep 1; done; return 1; }
state() { launchctl print "$job" 2>&1 | grep -E "state =|runs =|exit code|program|path =" | tr -s '\t ' ' ' | tr '\n' ';'; echo; }
logs() {
  echo "--- launchd.log"; sudo grep -h -iE "localgpt" /var/log/com.apple.xpc.launchd/launchd.log | tail -40 | cut -c1-600
  echo "--- unified"
  sudo log show --last "$1" --info --debug --style compact --predicate '(process IN {"launchd","xpcproxy","amfid","smd","backgroundtaskmanagementd","syspolicyd","lsd","taskgated-helper","trustd","runningboardd"} OR process == "kernel") AND (eventMessage CONTAINS[c] "localgpt" OR eventMessage CONTAINS[c] "constraint" OR eventMessage CONTAINS[c] "spawn" OR eventMessage CONTAINS[c] "AMFI")' | grep -v "BTMConfig" | tail -160 | cut -c1-700
}
sw_vers; codesign -dvvv "$app" 2>&1 | grep -E "CDHash|Identifier|flags"
mdfind "kMDItemCFBundleIdentifier == com.localgpt.home"
"$ls" -dump | grep -E "path:.*localGPT" 
osascript -e 'quit app "localGPT Home"'; sleep 5; pgrep -lf "localGPT Home"
"$home" --background on
if up 5; then echo "RESULT good"; state; logs 1m; exit 0; fi
echo "RESULT bad"; state; logs 3m
sfltool dumpbtm 2>/dev/null | grep -B6 -A14 localgpt
echo "=== A kickstart"; launchctl kickstart -k "$job"; up 12 && echo "FIXED by A" ; state
echo "=== B lsregister, wait for launchd's own retry"; "$ls" -f "$app"; up 25 && echo "FIXED by B"; state
echo "=== C off, lsregister, on"; "$home" --background off; sleep 2; "$ls" -u "$app"; "$ls" -f "$app"; sleep 2; "$home" --background on; up 5 && echo "FIXED by C"; state
echo "=== D off, 20 seconds, on"; "$home" --background off; sleep 20; "$home" --background on; up 5 && echo "FIXED by D"; state
echo "=== E sign again, on"; "$home" --background off; codesign --force --sign - "$app"; security delete-generic-password -s localGPT.home.v1 >/dev/null; rm -rf "$HOME/Library/Application Support/localGPT Home"; "$home" --background on; up 5 && echo "FIXED by E"; state
echo "=== F in Applications"; "$home" --background off; security delete-generic-password -s localGPT.home.v1 >/dev/null; rm -rf "$HOME/Library/Application Support/localGPT Home"; ditto "$app" "/Applications/localGPT Home.app"; "/Applications/localGPT Home.app/Contents/MacOS/localGPT Home" --background on; up 5 && echo "FIXED by F"; state
logs 1m
exit 1
