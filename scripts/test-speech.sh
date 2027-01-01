#!/bin/bash
# Lets this Mac's own voice say a sentence, and checks that Home's test server writes it down with Apple's recognition.
# It uses synthetic data in a temporary folder, no microphone and no real home. The first time, macOS may download a model.
# It says so and passes on a Mac that has no recognition Home can use, such as some virtual ones. --must makes that a failure.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product HomeTestServer
server="$(swift build --show-bin-path)/HomeTestServer"
folder="$(mktemp -d)" port=8479 pid=""
trap 'if [[ -n "$pid" ]]; then kill "$pid" 2> /dev/null || true; fi; rm -rf "$folder"' EXIT
mkdir "$folder/home"
HOME_TEST_SPEECH=mac "$server" "$folder/home" "$port" > "$folder/log" 2>&1 &
pid=$!
for _ in $(seq 60); do if grep -q '^ready ' "$folder/log"; then break; fi; sleep 0.5; done
code="$(sed -n 's/^ready .*#setup=//p' "$folder/log")"
address="http://127.0.0.1:$port"
session="$(curl -fsS "$address/api/setup" -H "Origin: $address" -H "Content-Type: application/json" \
    -d "{\"code\":\"$code\",\"name\":\"Sam\",\"password\":\"correct horse battery\"}" | sed 's/.*"session":"\([^"]*\)".*/\1/')"
ask() { curl -sS --max-time 90 -H "Authorization: Bearer $session" -H "Origin: $address" "$@"; }
standing() { ask "$address/api/voice?language=en-US"; }

now="$(standing)"
echo "Speech on this Mac ($(sw_vers -productVersion)): $now"
if [[ "$now" == *needsSetup* ]]; then
    ask "$address/api/admin/voice" -H "Content-Type: application/json" -d '{"language":"en-US"}'
    echo
    for _ in $(seq 60); do
        now="$(standing)"
        if [[ "$now" != *preparing* ]]; then break; fi
        sleep 3
    done
    echo "After getting ready: $now"
fi
if [[ "$now" != *'"ready"'* ]]; then
    echo "This Mac has no recognition that Home can use, so nothing was tried."
    if [[ "${1:-}" == --must ]]; then exit 1; fi
    exit 0
fi

say -o "$folder/said.wav" --data-format=LEI16@16000 "What do seals eat in the winter? Please keep the answer short."
# The sound alone, without the file's header.
python3 - "$folder/said.wav" "$folder/said.raw" <<'PY'
import sys, wave
with wave.open(sys.argv[1]) as sound, open(sys.argv[2], "wb") as raw:
    assert (sound.getframerate(), sound.getnchannels(), sound.getsampwidth()) == (16000, 1, 2)
    raw.write(sound.readframes(sound.getnframes()))
PY
started=$SECONDS
heard="$(ask "$address/api/voice/text?language=en-US" -H "Content-Type: application/octet-stream" --data-binary "@$folder/said.raw")"
echo "It heard, in about $((SECONDS - started)) seconds: $heard"
grep -qi 'winter' <<< "$heard"
grep -qi 'answer short' <<< "$heard"
