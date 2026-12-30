#!/bin/bash
# Install or update localGPT Home on this Mac, keeping a way back.
#
#   bash scripts/install-home.sh          build, copy the data, try the upgrade on the copy, then install
#   bash scripts/install-home.sh --back   return to the app and data from before the last update
#
# Nothing is deleted. Copies stay in ~/Library/Application Support/localGPT Home copies until you remove them.
set -euo pipefail
cd "$(dirname "$0")/.."

name="localGPT Home"
support="$HOME/Library/Application Support"
data="$support/$name"
copies="$support/$name copies"
built="$PWD/.build/$name.app"
fresh="$PWD/.build/new/$name.app"
earlier="$PWD/.build/earlier.app"
installed="/Applications/$name.app"
label="com.localgpt.home.server"
# Names the app by its place. The app writes it again when it opens, if Home stays on in the background.
agent="$HOME/Library/LaunchAgents/$label.plist"
port=8470

say() { printf '\n%s\n' "$*"; }
stop() { printf '\n%s\n' "$*" >&2; exit 1; }
trap 'printf "\nStopped before the end. Your data has not been deleted.\n" >&2' ERR
# An app that was used from the build folder goes back there whatever happens. The new one must never open the real data
# from there, because that would upgrade it without a copy.
trap 'if [[ -d "$earlier" ]]; then rm -rf "$built"; mv "$earlier" "$built"; fi' EXIT

running() { pgrep -f "$name.app/Contents/MacOS/$name" >/dev/null || lsof -tnP -iTCP:$port -sTCP:LISTEN >/dev/null; }

# Ends the background service first, or macOS would start it again.
turn_off() {
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    osascript -e 'if application id "com.localgpt.home" is running then tell application id "com.localgpt.home" to quit' >/dev/null 2>&1 || true
    for _ in $(seq 60); do
        running || return 0
        sleep 1
    done
    stop "localGPT Home is still running, or another program uses port $port. Quit it, then run this again."
}

put() { # Puts an app in place by renaming, so there is never half an app.
    rm -rf "$2.new"
    ditto "$1" "$2.new"
    mv "$2.new" "$2"
}

new_place() { # A folder that doesn't exist yet
    mkdir -p "$copies"
    chmod 700 "$copies"
    place="$copies/$1 $(date '+%Y-%m-%d %H.%M.%S')"
    mkdir "$place"
}

go_back() {
    local last
    [[ -f "$copies/last" ]] || stop "There is no earlier version to go back to."
    last="$(cat "$copies/last")"
    [[ -f "$last/data/home.v1.db" && -d "$last/$name.app" ]] || stop "The copy in \"$last\" is not complete, so nothing was changed."
    say "Going back to the app and data from \"$last\"."
    echo "Anything added in Home since then won't be in it, but is kept beside it."
    turn_off
    rm -rf "$data.new"
    ditto "$last/data" "$data.new"
    diff -r "$last/data" "$data.new" >/dev/null || stop "The copy could not be read back, so nothing was changed."
    new_place "undone"
    [[ -d "$data" ]] && mv "$data" "$place/data"
    mv "$data.new" "$data"
    [[ -d "$installed" ]] && mv "$installed" "$place/$name.app"
    put "$last/$name.app" "$installed"
    rm "$copies/last"
    rm -f "$agent"
    open "$installed"
    say "Done. The newer app and data are in \"$place\"."
}

[[ "$(uname)" == Darwin ]] || stop "This runs on a Mac."
[[ -w /Applications ]] || stop "This Mac account can't add apps to Applications. Use an administrator account."
case "${1:-}" in
    --back) go_back; exit 0 ;;
    "") ;;
    *) stop "Use no option to install, or --back to return to the version before." ;;
esac

rm -rf .build/new
mkdir -p .build/new
# The check on GitHub's Macs uses the app that is already built.
if [[ -n "${HOME_ALREADY_BUILT:-}" ]]; then
    ditto "$built" "$fresh"
else
    say "1 of 4 · Building. The first time takes several minutes."
    command -v swift >/dev/null || stop "Install Xcode from the App Store and open it once, then run this again."
    if [[ -d "$built" ]]; then
        if pgrep -f "$built/Contents/MacOS/" >/dev/null; then turn_off; fi
        rm -rf "$earlier"
        mv "$built" "$earlier"
    fi
    bash scripts/build-home.sh
    mv "$built" "$fresh"
    if [[ -d "$earlier" ]]; then mv "$earlier" "$built"; fi
fi

say "2 of 4 · Turning Home off and copying its data."
turn_off
if [[ -e "$data/home.v1.db" || -e "$data/restore-decided" ]]; then
    size=$(du -sk "$data" | cut -f1)
    free=$(df -k "$support" | awk 'NR == 2 { print $4 }')
    (( free > size * 3 + 1048576 )) || stop "There isn't enough free disk space to copy your data safely."
    new_place "before"
    ditto "$data" "$place/data"
    diff -r "$data" "$place/data" >/dev/null || stop "The copy doesn't match your data, so nothing was changed."
    echo "Copied to \"$place\"."

    say "3 of 4 · Trying the upgrade on the copy. If macOS asks about your keychain, enter your Mac password and choose Always Allow."
    "$fresh/Contents/MacOS/$name" --rehearse "$place/data" || stop "Nothing was installed and your data is unchanged. Open the app you used before to go on."
else
    place=""
    say "3 of 4 · There is no saved home yet, so there is nothing to upgrade."
fi

say "4 of 4 · Installing."
rm -f "$copies/last"
if [[ -d "$installed" ]]; then
    if [[ -z "$place" ]]; then new_place "before"; fi
    mv "$installed" "$place/$name.app"
elif [[ -n "$place" && -z "${HOME_ALREADY_BUILT:-}" && -d "$built" ]]; then
    mv "$built" "$place/$name.app"
fi
if [[ -n "$place" && -d "$place/data" && -d "$place/$name.app" ]]; then printf '%s' "$place" > "$copies/last"; fi
put "$fresh" "$installed"
rm -f "$agent"
open "$installed"
say "Done. localGPT Home is in Applications. Choose Open in Browser in its window."
if [[ -f "$copies/last" ]]; then echo "To return to the version before: bash scripts/install-home.sh --back"; fi
