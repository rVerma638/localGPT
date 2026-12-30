#!/bin/bash
# Install or update localGPT Home on this Mac, keeping a way back.
#
#   bash scripts/install-home.sh          build, copy the data, try the upgrade on the copy, then install
#   bash scripts/install-home.sh --back   return to the app and data from before the last update
#
# Copies stay in ~/Library/Application Support/localGPT Home copies until you remove them.
#
# The app and the data are replaced as a pair. Both replacements are made and checked beside the real ones first, under
# names with a random part. The journal "swapping" is written before they are made, and says which names are this
# script's and how far it got. If the script fails or is interrupted, the journal is used to put the earlier pair back, at
# once or the next time the script runs. Nothing that isn't in the journal is touched.
set -euo pipefail
cd "$(dirname "$0")/.."

name="localGPT Home"
support="$HOME/Library/Application Support"
data="$support/$name"
copies="$support/$name copies"
applications="${HOME_TEST_APPLICATIONS:-/Applications}"
installed="$applications/$name.app"
built="$PWD/.build/$name.app"
fresh="$PWD/.build/new/$name.app"
earlier="$PWD/.build/earlier.app"
label="com.localgpt.home.server"
# Names the app by its place. The app writes it again when it opens, if Home stays on in the background.
agent="$HOME/Library/LaunchAgents/$label.plist"
port=8470
place=""

say() { printf '\n%s\n' "$*"; }
stop() { printf '\n%s\n' "$*" >&2; exit 1; }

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

new_place() { # A folder that doesn't exist yet
    local base count=1
    mkdir -p "$copies"
    chmod 700 "$copies"
    base="$copies/$1 $(date '+%Y-%m-%d %H.%M.%S')"
    place="$base"
    while [[ -e "$place" ]]; do count=$((count + 1)); place="$base ($count)"; done
    mkdir "$place"
}

copy() { # A checked copy. An app holds links of its own, which stay links.
    [[ ! -e "$2" && ! -L "$2" ]] || stop "\"$2\" exists already, so nothing was changed."
    ditto "$1" "$2"
    diff -r "$1" "$2" >/dev/null || stop "A copy of \"$1\" could not be read back, so nothing was changed."
}

# Stops unless a folder holds a whole home that can be copied. Another database would mean that the accounts are missing.
check_data() {
    local odd
    [[ ! -L "$1" ]] || stop "\"$1\" is a link to another place. Move the folder itself there, then run this again."
    odd="$(find "$1" ! -type f ! -type d | head -n 1)"
    [[ -z "$odd" ]] || stop "\"$odd\" is a link or a special file, so it can't be copied safely. Nothing was changed."
    [[ ! -e "$1/restore-decided" ]] || stop "A backup is still being restored. Open the localGPT Home app you already have to finish it, then run this again."
    [[ -f "$1/home.v1.db" ]] || stop "\"$1\" has no accounts file, so nothing was changed."
}

has_home() { [[ -L "$data" ]] || { [[ -d "$data" ]] && [[ -n "$(find "$data" \( -name '*.db' -o -name restore-decided \) | head -n 1)" ]]; }; }

# --- Replacing the app, or the app and the data

token="" step="" items=()

journal() { # Writes how far this got, in one step
    local item
    { printf '%s\n%s\n' "$token" "$1"; for item in "${items[@]}"; do printf '%s\n' "$item"; done; } > "$copies/swapping.part"
    mv "$copies/swapping.part" "$copies/swapping"
    step="$1"
}

# The journal decides what is moved and deleted, so only one that this script could have written is used.
read_journal() {
    local line number=0
    token="" step="" items=()
    while IFS= read -r line; do
        number=$((number + 1))
        case $number in
            1) token="$line" ;;
            2) step="$line" ;;
            *) case "$line" in "yes:$installed" | "no:$installed" | "yes:$data" | "no:$data") items+=("$line") ;; *) return 1 ;; esac ;;
        esac
    done < "$copies/swapping"
    [[ ! -L "$copies/swapping" && "$token" =~ ^[0-9a-f]{32}$ && "$step" =~ ^(making|moving|done)$ && ${#items[@]} -ge 1 && ${#items[@]} -le 2 ]]
}

# Puts the earlier pair back after an unfinished swap, or tidies up after a finished one. It can be interrupted and run again.
recover() {
    local entry item
    [[ -e "$copies/swapping" || -L "$copies/swapping" ]] || return 0
    if ! read_journal; then
        echo "\"$copies/swapping\" isn't a list that this script wrote, so nothing was changed. Move it elsewhere, then run this again." >&2
        return 1
    fi
    if [[ "$step" == moving ]]; then
        for entry in "${items[@]}"; do
            item="${entry#*:}"
            if [[ -e "$item.$token.old" ]]; then
                rm -rf "$item.$token.new"
                # What is in place is a copy of something that is kept.
                if [[ -e "$item" ]]; then mv "$item" "$item.$token.new"; fi
                mv "$item.$token.old" "$item"
            elif [[ "$entry" == no:* && -e "$item" ]]; then
                mv "$item" "$item.$token.new"
            fi
        done
        journal making
        echo "The app and data from before are in place." >&2
    fi
    if [[ "$step" == "done" ]]; then keep_old "replaced"; fi
    for entry in "${items[@]}"; do rm -rf "${entry#*:}.$token.new"; done
    rm "$copies/swapping"
}

keep_old() { # Moves what was replaced to the copies folder
    local entry item target
    for entry in "${items[@]}"; do
        item="${entry#*:}"
        [[ -e "$item.$token.old" ]] || continue
        if [[ "$kept" == "" ]]; then new_place "$1"; kept="$place"; fi
        target="$kept/data"
        if [[ "$item" == "$installed" ]]; then target="$kept/$name.app"; fi
        mv "$item.$token.old" "$target"
    done
}
kept=""

make() { # make <real place> <what to put there> [<another place> <what to put there>]
    local entry
    mkdir -p "$copies"
    chmod 700 "$copies"
    token="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
    [[ ${#token} == 32 ]] || stop "No random name could be made, so nothing was changed."
    items=()
    local sources=()
    while (( $# > 0 )); do
        [[ ! -e "$1.$token.new" && ! -L "$1.$token.new" && ! -e "$1.$token.old" && ! -L "$1.$token.old" ]] || stop "\"$1.$token\" exists already, so nothing was changed."
        if [[ -e "$1" ]]; then items+=("yes:$1"); else items+=("no:$1"); fi
        sources+=("$2")
        shift 2
    done
    journal making
    local index
    for index in "${!items[@]}"; do
        entry="${items[$index]}"
        copy "${sources[$index]}" "${entry#*:}.$token.new"
    done
}

swap() { # Puts what "make" made in place
    local entry item
    journal moving
    for entry in "${items[@]}"; do item="${entry#*:}"; if [[ "$entry" == yes:* ]]; then mv "$item" "$item.$token.old"; fi; done
    for entry in "${items[@]}"; do item="${entry#*:}"; mv "$item.$token.new" "$item"; done
    # From here on the new pair counts.
    journal "done"
}

remember() { # The pair that --back returns to
    printf '%s' "$1" > "$copies/last.part"
    mv "$copies/last.part" "$copies/last"
}

leave() {
    local status=$?
    trap - EXIT
    trap '' INT TERM HUP
    set +e
    # Unless reading the journal is what failed
    if [[ -z "$unreadable" ]]; then recover; fi
    # An app that was used from the build folder goes back there whatever happens. The new one must never open the real
    # data from there, because that would upgrade it without a copy.
    if [[ -d "$earlier" ]]; then rm -rf "$built"; mv "$earlier" "$built"; fi
    if (( status != 0 )); then printf '\nStopped before the end. Your data has not been deleted.\n' >&2; fi
    exit "$status"
}

start() { # Opens the installed app and waits until it answers
    rm -f "$agent"
    open "$installed" || return 1
    echo "Waiting for Home to start. If macOS asks about your keychain, enter your Mac password and choose Always Allow."
    curl --retry "${HOME_TEST_PATIENCE:-180}" --retry-delay 1 --retry-connrefused -fsS "http://127.0.0.1:$port/api/state" >/dev/null 2>&1
}

go_back() {
    local last
    [[ -f "$copies/last" ]] || stop "There is no earlier version to go back to."
    last="$(cat "$copies/last")"
    [[ -d "$last/data" && -d "$last/$name.app" ]] || stop "The copy in \"$last\" is not complete, so nothing was changed."
    check_data "$last/data"
    [[ ! -L "$data" ]] || stop "\"$data\" is a link to another place, so nothing was changed."
    say "Going back to the app and data from \"$last\"."
    echo "Anything added in Home since then won't be in it, but is kept in the copies folder."
    turn_off
    make "$installed" "$last/$name.app" "$data" "$last/data"
    swap
    keep_old "undone"
    rm "$copies/swapping"
    echo "The newer app and data are in \"$kept\"."
    # Until Home has started, going back can be tried again.
    start || stop "The earlier app and data are in place, but Home hasn't answered yet. Open localGPT Home in Applications. If that doesn't help, run this again with --back."
    rm "$copies/last"
    say "Done."
}

[[ "$(uname)" == Darwin ]] || stop "This runs on a Mac."
[[ -w "$applications" ]] || stop "This Mac account can't add apps to Applications. Use an administrator account."
[[ ! -L "$installed" ]] || stop "\"$installed\" is a link, so nothing was changed. Remove it, then run this again."
case "${1:-}" in "" | --back) ;; *) stop "Use no option to install, or --back to return to the version before." ;; esac

unreadable=""
trap leave EXIT
trap 'exit 130' INT TERM HUP
if [[ -e "$copies/swapping" || -L "$copies/swapping" ]]; then
    read_journal || unreadable=yes
    if [[ -z "$unreadable" ]]; then turn_off; fi
    recover
fi
kept=""
if [[ -d "$earlier" ]]; then rm -rf "$built"; mv "$earlier" "$built"; fi
if [[ "${1:-}" == --back ]]; then go_back; exit 0; fi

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
        mv "$built" "$earlier"
    fi
    bash scripts/build-home.sh
    mv "$built" "$fresh"
    if [[ -d "$earlier" ]]; then mv "$earlier" "$built"; fi
fi

say "2 of 4 · Turning Home off and copying its data."
turn_off
old_app=""
if [[ -d "$installed" ]]; then old_app="$installed"
elif [[ -d "$built" && -z "${HOME_ALREADY_BUILT:-}" ]]; then old_app="$built"; fi
if has_home; then
    check_data "$data"
    size=$(du -sk "$data" | cut -f1)
    free=$(df -k "$support" | awk 'NR == 2 { print $4 }')
    (( free > size * 3 + 1048576 )) || stop "There isn't enough free disk space to copy your data safely."
    new_place "before"
    copy "$data" "$place/data"
    if [[ -n "$old_app" ]]; then copy "$old_app" "$place/$name.app"; fi
    echo "Copied to \"$place\"."

    say "3 of 4 · Trying the upgrade on the copy. If macOS asks about your keychain, enter your Mac password and choose Always Allow."
    "$fresh/Contents/MacOS/$name" --rehearse "$place/data" || stop "Nothing was installed and your data is unchanged. Open the app you used before to go on."
else
    mkdir -p "$copies"
    chmod 700 "$copies"
    say "3 of 4 · There is no saved home yet, so there is nothing to upgrade."
fi

say "4 of 4 · Installing."
make "$installed" "$fresh"
# Before anything moves, so a way back exists however this ends. If the swap is undone, it leads to the same app and data.
if [[ -n "$place" && -n "$old_app" ]]; then remember "$place"; else rm -f "$copies/last"; fi
swap
if [[ -n "$place" && -n "$old_app" ]]; then
    rm -rf "$installed.$token.old"
    # The copy is kept. Left here, it would be a second app that can't open the upgraded data.
    if [[ "$old_app" == "$built" ]]; then rm -rf "$built"; fi
else
    keep_old "before"
fi
rm "$copies/swapping"
if ! start; then
    if [[ -f "$copies/last" ]]; then stop "The new app is in Applications, but Home hasn't answered yet. If macOS asks about your keychain, allow it. To return to the version before: bash scripts/install-home.sh --back"; fi
    stop "The new app is in Applications, but Home hasn't answered yet. If macOS asks about your keychain, allow it, or open the app again."
fi
say "Done. localGPT Home is in Applications. Choose Open in Browser in its window."
if [[ -f "$copies/last" ]]; then echo "To return to the version before: bash scripts/install-home.sh --back"; fi
