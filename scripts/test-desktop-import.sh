#!/bin/bash
# Brings made-up localGPT.app data into the real localGPT Home app, with its real folder names and the real Keychain.
# It replaces what is in both apps' folders, so it runs only on GitHub's Macs. The browser tests must have built the test server.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "This test runs only on GitHub's Macs."; exit 1; }
cd "$(dirname "$0")/.."
support="$HOME/Library/Application Support"
app="$PWD/.build/localGPT Home.app"
desktop="$support/localGPT"
[[ ! -e "$desktop" ]] || { echo "localGPT.app has data here, so nothing was done."; exit 1; }
work="$(mktemp -d)"
keys="$work/made-up.keychain-db"
list=()
while read -r line; do list+=("$(sed 's/^ *"//; s/"$//' <<< "$line")"); done < <(security list-keychains -d user)
server=""
finish() {
    [[ -z "$server" ]] || kill "$server" 2> /dev/null || true
    security list-keychains -d user -s "${list[@]}" || true
    security delete-keychain "$keys" 2> /dev/null || true
    rm -rf "$work" "$desktop"
}
trap finish EXIT

osascript -e 'quit app "localGPT Home"' || true
for _ in $(seq 30); do lsof -tnP -iTCP:8470 -sTCP:LISTEN > /dev/null || break; sleep 1; done
rm -rf "$support/localGPT Home"

# The test server writes the made-up data, in localGPT.app's own formats.
mkdir "$work/sample"
.build/debug/HomeTestServer "$work/sample" 18479 desktop > "$work/ready.txt" & sample=$!
for _ in $(seq 60); do grep -q '^ready' "$work/ready.txt" && break; sleep 0.5; done
kill "$sample"
cp -R "$work/sample/desktop-app" "$desktop"
image() { (cd "$desktop" && find . -type f | sort | while read -r file; do stat -f '%N %m %z' "$file"; shasum -a 256 "$file"; done); }
before="$(image)"

# A keychain of its own, with two made-up keys that this build of Home may read without a person to answer.
security create-keychain -p made-up "$keys"
security unlock-keychain -p made-up "$keys"
security list-keychains -d user -s "$keys"
hash="$(codesign -dvvv "$app" 2>&1 | sed -n 's/^CDHash=//p')"
add() {
    security add-generic-password -A -s "$1" -a "$2" -X "$3" "$keys"
    security set-generic-password-partition-list -S "apple-tool:,apple:,cdhash:$hash" -s "$1" -a "$2" -k made-up "$keys" > /dev/null
}
add localGPT.home.v1 main "$(printf '05%.0s' $(seq 32))"
add localGPT.chat.v1 history "$(printf '06%.0s' $(seq 32))"

"$app/Contents/MacOS/localGPT Home" --serve & server=$!
python3 - <<'PY'
import base64, hashlib, hmac, json, time, urllib.error, urllib.request

home = "http://127.0.0.1:8470"
session = {}

def call(method, path, body=None, expect=200):
    headers = {"Origin": home, "Content-Type": "application/json", **session}
    request = urllib.request.Request(home + "/api" + path, None if body is None else json.dumps(body).encode(), headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=60) as answer: status, data = answer.status, answer.read()
    except urllib.error.HTTPError as error: status, data = error.code, error.read()
    assert status == expect, (path, status, data)
    return json.loads(data)

for _ in range(60):
    try: call("GET", "/state"); break
    except (urllib.error.URLError, ConnectionError): time.sleep(0.5)
else: raise SystemExit("Home never answered. It may be waiting for its own key.")

# The setup code follows from Home's key, here the made-up one.
first = hmac.new(bytes(32), bytes([5] * 32), hashlib.sha256).digest()
code = base64.urlsafe_b64encode(hmac.new(first, b"localGPT/home/v1/setup\x01", hashlib.sha256).digest()).decode().rstrip("=")
session["Authorization"] = "Bearer " + call("POST", "/setup", {"code": code, "name": "Sam", "password": "correct horse battery"})["session"]
assert call("GET", "/migration") == {"available": True, "step": "closed"}, "Home found the folder and asked for nothing"
call("POST", "/migration/preview", {}, expect=409)
state = call("POST", "/migration/open", {})
for _ in range(60):
    if state["step"] != "asking": break
    time.sleep(0.5)
    state = call("GET", "/migration")
assert state["step"] == "open", state
found = {part["kind"]: part["added"] for part in call("POST", "/migration/import", {})["parts"]}
assert found == {"chats": 4, "files": 1, "facts": 1, "digests": 1, "schedules": 1, "results": 1}, found
assert len(call("GET", "/chats")) == 4
print("Brought over", found)
PY
[[ "$(image)" == "$before" ]]
echo "localGPT.app's data is as it was."
