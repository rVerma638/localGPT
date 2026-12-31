#!/bin/bash
# Checks scripts/install-home.sh with the app that is already built. It uses localGPT Home's real places, so it runs only
# on GitHub's Macs.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "This test runs only on GitHub's Macs."; exit 1; }
cd "$(dirname "$0")/.."
export HOME_ALREADY_BUILT=1
page=http://127.0.0.1:8470
support="$HOME/Library/Application Support"
app="/Applications/localGPT Home.app"
answers() { curl --retry 40 --retry-delay 1 --retry-connrefused -fsS "$page/api/state"; echo; }
count() { find "$support/localGPT Home copies" -maxdepth 1 -name "$1 *" | wc -l | tr -d ' '; }

rm -rf "$support/localGPT Home copies" "$app"
bash scripts/install-home.sh
answers
pgrep -f "$app/Contents/MacOS/"
[[ ! -e "$support/localGPT Home copies/last" ]]
before="$(count before)"

bash scripts/install-home.sh | tee install.txt
answers
grep "The upgrade works on a copy" install.txt
[[ "$(count before)" == $((before + 1)) ]]
kept="$(cat "$support/localGPT Home copies/last")"
[[ -f "$kept/data/home.v1.db" && -d "$kept/localGPT Home.app" ]]
[[ -z "$(find "$kept" -name 'trial-*')" ]]
[[ "$(stat -f %Lp "$support/localGPT Home copies")" == 700 ]]
echo "Updated, with a copy."

# A damaged home isn't upgraded, and the app that is installed stays.
osascript -e 'quit app "localGPT Home"'
sleep 5
cp "$support/localGPT Home/home.v1.db" sound.db
printf 'not a database, and long enough to be read as one' > "$support/localGPT Home/home.v1.db"
if bash scripts/install-home.sh; then echo "A damaged home was accepted"; exit 1; fi
[[ -d "$app" && "$(cat "$support/localGPT Home copies/last")" == "$kept" ]]
cp sound.db "$support/localGPT Home/home.v1.db"
echo "Refused a damaged home."

touch "$support/localGPT Home/added-later"
bash scripts/install-home.sh --back
answers
[[ ! -e "$support/localGPT Home/added-later" && "$(count undone)" == 1 ]]
if bash scripts/install-home.sh --back; then echo "Went back twice"; exit 1; fi
echo "Went back, and kept what was newer."

# Stage runs beside the real Home, with its own data, key and address.
state="$(answers)"
bash scripts/build-home.sh --stage
bash scripts/install-home.sh --stage
stage=http://127.0.0.1:8471
curl -fsS "$stage/api/state" | grep '"needsSetup":true'
curl -fsS "$stage/" | grep '<body class="stage">'
[[ "$(answers)" == "$state" ]]
if curl -fsS "$page/" | grep 'class="stage"'; then echo "The real Home says it is Stage"; exit 1; fi
[[ -f "$support/localGPT Home Stage/home.v1.db" ]]
security find-generic-password -s localGPT.home.stage.v1 >/dev/null
security find-generic-password -s localGPT.home.v1 >/dev/null
lsof -nP -iTCP:8471 -sTCP:LISTEN | grep '127.0.0.1:8471'
bash scripts/install-home.sh --stage | grep "The upgrade works on a copy"
[[ "$(answers)" == "$state" ]]
bash scripts/install-home.sh --stage --back
[[ "$(answers)" == "$state" ]]
echo "Stage was installed, updated and returned while the real Home stayed on."
