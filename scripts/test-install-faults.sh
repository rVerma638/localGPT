#!/bin/bash
# Stops scripts/install-home.sh at every command that changes a file, once by a failure and once by killing it, and checks
# that the app and the data always belong together. It uses stand-ins for the app and for macOS, in temporary folders.
set -euo pipefail
cd "$(dirname "$0")/.."
script="$PWD/scripts/install-home.sh"
root="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$root"' EXIT
mkdir "$root/bin"
stand_in() { printf '#!/bin/bash\n%s\n' "$2" > "$root/bin/$1"; chmod +x "$root/bin/$1"; }
stand_in uname 'echo Darwin'
for tool in launchctl osascript swift; do stand_in "$tool" 'exit 0'; done
for tool in lsof pgrep; do stand_in "$tool" 'exit 1'; done
stand_in df 'echo; echo "x 0 0 999999999 0"'
# Opening an app upgrades the data, and an earlier app refuses newer data.
stand_in open 'app="$(cat "$1/version")"; file="$HOME/Library/Application Support/$(basename "$1" .app)/home.v1.db"
/bin/mkdir -p "$(dirname "$file")"
[[ "$app" == new || "$(cat "$file")" == old* ]] || { echo refused > "$HOME/refused"; exit 0; }
if [[ "$app" == new ]]; then echo "new, upgraded" > "$file"; fi'
stand_in curl '[[ -z "${SILENT:-}" ]]'
# The Nth of these commands does half its work or none, and then fails or takes the script with it.
real="$PATH"
for tool in mv rm mkdir ditto chmod; do
    stand_in "$tool" "export PATH='$real'
n=\$((\$(cat \"\$COUNT\") + 1)); echo \$n > \"\$COUNT\"
act() { if [[ $tool == ditto ]] && ! command -v ditto >/dev/null; then command mkdir -p \"\$2\"; cp -a \"\$1/.\" \"\$2/\"; else command $tool \"\$@\"; fi; }
if [[ \$n == \"\${FAIL_AT:-}\" ]]; then
    if [[ $tool == ditto ]]; then command mkdir -p \"\$2\"; fi
    if [[ \"\$HOW\" == kill ]]; then kill -9 \$PPID; fi
    if [[ \"\$HOW\" == interrupt ]]; then act \"\$@\"; kill -TERM \$PPID; exit 0; fi
    exit 1
fi
act \"\$@\""
done

app() { mkdir -p "$1/Contents/MacOS"; printf '#!/bin/bash\nexit "${REFUSE:-0}"\n' > "$1/Contents/MacOS/localGPT Home"; chmod +x "$1/Contents/MacOS/localGPT Home"; echo "$2" > "$1/version"; }
prepare() { # A Mac with the earlier app, in Applications or in the build folder
    rm -rf "$root/mac"
    mkdir -p "$root/mac/repo/scripts" "$root/mac/Applications" "$root/mac/home/Library/Application Support/localGPT Home"
    cp "$script" "$root/mac/repo/scripts/"
    { echo 'set -e; name="localGPT Home${1:+ Stage}"; app=".build/$name.app"; rm -rf "$app"; mkdir -p "$app/Contents/MacOS"; echo new > "$app/version"'
      echo 'printf "#!/bin/bash\nexit \"\${REFUSE:-0}\"\n" > "$app/Contents/MacOS/$name"; chmod +x "$app/Contents/MacOS/$name"'; } > "$root/mac/repo/scripts/build-home.sh"
    mkdir -p "$root/mac/repo/.build"
    if [[ "$1" == installed ]]; then app "$applications/localGPT Home.app" old; else app "$root/mac/repo/.build/localGPT Home.app" old; fi
    echo "old" > "$data/home.v1.db"
}
applications="$root/mac/Applications"
data="$root/mac/home/Library/Application Support/localGPT Home"
copies="$data copies"
install() {
    echo 0 > "$root/count"
    (cd "$root/mac/repo" && HOME="$root/mac/home" COUNT="$root/count" HOME_TEST_APPLICATIONS="$applications" PATH="$root/bin:$PATH" \
        bash scripts/install-home.sh "$@") > "$root/log" 2>&1
}
wrong() { echo "Wrong: $*"; cat "$root/log"; find "$root/mac" | sort; exit 1; }
version() { cat "$1/version" 2>/dev/null || echo none; }
now() { # The app and the data that someone would use next
    local used; used="$(version "$applications/localGPT Home.app")"
    if [[ "$used" == none ]]; then used="$(version "$root/mac/repo/.build/localGPT Home.app")"; fi
    echo "$used/$(cut -d, -f1 "$data/home.v1.db" 2>/dev/null || echo none)"
}
settled() { # Nothing half done is left
    [[ ! -e "$root/mac/home/refused" ]] || wrong "$1: an app was opened with data it can't use"
    for item in "$applications/localGPT Home.app" "$data"; do
        [[ -z "$(find "$(dirname "$item")" -maxdepth 1 -name "$(basename "$item").*.*")" ]] || wrong "$1: something was left beside $item"
    done
    # Only a finished one may wait for the next run, which opens Home.
    [[ ! -e "$copies/swapping" ]] || [[ "$(sed -n 2p "$copies/swapping")" == "done" && "${2:-}" != "end" ]] || wrong "$1: a swap was left open"
}

tried=0
for from in installed built; do for what in install back; do for how in fail kill interrupt; do
    for step in $(seq 200); do
        prepare "$from"
        if [[ "$what" == back ]]; then install || wrong "the first update"; [[ "$(now)" == new/new ]] || wrong "the first update"; echo "new, later" > "$data/home.v1.db"; fi
        option=""; if [[ "$what" == back ]]; then option=--back; fi
        status=0
        FAIL_AT=$step HOW=$how install $option || status=$?
        if (( $(cat "$root/count") < step )); then break; fi
        tried=$((tried + 1))
        case="$from, $what, $how at $step"
        if [[ "$how" != kill ]]; then
            settled "$case"
            # After the swap the new app may open the earlier data, because the way back is already complete.
            if [[ "$what" == install && "$(now)" == new/old ]]; then
                kept="$(cat "$copies/last")"
                [[ "$(cat "$kept/data/home.v1.db")" == old && "$(version "$kept/localGPT Home.app")" == old ]] || wrong "$case: no way back"
            else
                [[ "$(now)" == old/old || "$(now)" == new/new ]] || wrong "$case: $(now)"
            fi
        fi
        # The newer data is never lost.
        if [[ "$what" == back ]]; then grep -rqs "new, later" "$root/mac/home" || wrong "$case: the newer data is gone"; fi
        grep -rqsx old "$root/mac/home" || wrong "$case: the older data is gone"
        # The next run puts things right by itself and gets to the end.
        if [[ "$what" == back && ! -e "$copies/last" ]]; then [[ "$(now)" == old/old ]] || wrong "$case: no way back is left"; continue; fi
        # Without a journal, the new app counts as opened. That is the moment between removing the journal and opening it.
        opened=no; if [[ ! -e "$copies/swapping" && "$(version "$applications/localGPT Home.app")" == new ]]; then opened=yes; fi
        install $option || wrong "$case: the next run failed"
        settled "$case, next run" end
        # The next install keeps the pair from before the interrupted one, or saves the same again.
        if [[ "$what" == install && "$opened" == no ]]; then
            kept="$(cat "$copies/last")"
            [[ "$(cat "$kept/data/home.v1.db")" == old && "$(version "$kept/localGPT Home.app")" == old ]] || wrong "$case, next run: the way back leads elsewhere"
        fi
        if [[ "$what" == back ]]; then [[ "$(now)" == old/old ]] || wrong "$case, next run: $(now)"; else [[ "$(now)" == new/new ]] || wrong "$case, next run: $(now)"; fi
    done
done; done; done
echo "Stopped at $tried points. The app and the data always belonged together."

refused() { # What the script says, for a home it can't handle
    local before; before="$(cd "$root/mac" && find . -type f ! -path './repo/.build/new*' ! -path '*copies*' | sort | xargs -I{} cksum "{}")"
    if install ${2:-}; then wrong "$1 was accepted"; fi
    grep -q "$1" "$root/log" || wrong "$1 was not explained"
    [[ "$before" == "$(cd "$root/mac" && find . -type f ! -path './repo/.build/new*' ! -path '*copies*' | sort | xargs -I{} cksum "{}")" ]] || wrong "$1 changed something"
}
prepare installed; mkdir "$data/restore-decided"; cp "$data/home.v1.db" "$data/restore-decided/"; refused "still being restored"
rm "$data/home.v1.db"; refused "still being restored"
prepare installed; mv "$data/home.v1.db" "$data/files-shared.v1.db"; refused "no accounts file"
prepare installed; echo outside > "$root/outside"; ln -s "$root/outside" "$data/files-shared.v1.db"; refused "is a link"
prepare installed; mv "$data" "$root/mac/elsewhere"; ln -s "$root/mac/elsewhere" "$data"; refused "is a link"
prepare installed; REFUSE=1 refused "Nothing was installed"
prepare installed; install; ln -s "$root/outside" "$(cat "$copies/last")/data/files-shared.v1.db"; refused "is a link" --back
[[ "$(cat "$root/outside")" == outside ]]
echo "Refused what can't be copied safely, and changed nothing."

# Stage installs, updates and goes back without a change to the real app, its data or its copies, also when it is stopped.
real() { (cd "$root/mac" && find Applications/"localGPT Home.app" "home/Library/Application Support/localGPT Home" "home/Library/Application Support/localGPT Home copies" repo/.build/"localGPT Home.app" -type f 2>/dev/null | sort | xargs -I{} cksum "{}") || true; }
stage="$root/mac/home/Library/Application Support/localGPT Home Stage"
for from in installed built; do
    prepare "$from"
    if [[ "$from" == installed ]]; then install; fi
    before="$(real)"; [[ -n "$before" ]]
    install --stage || wrong "installing Stage"
    [[ "$(version "$applications/localGPT Home Stage.app")" == new && ! -e "$stage copies/last" ]] || wrong "installing Stage"
    if install --stage --back; then wrong "Stage went back without an earlier version"; fi
    rm -rf "$applications/localGPT Home Stage.app"; app "$applications/localGPT Home Stage.app" old
    cp "$applications/localGPT Home Stage.app/Contents/MacOS/localGPT Home" "$applications/localGPT Home Stage.app/Contents/MacOS/localGPT Home Stage"
    mkdir -p "$stage"; echo old > "$stage/home.v1.db"
    install --stage || wrong "updating Stage"
    [[ "$(cat "$stage/home.v1.db")" == new* && -e "$stage copies/last" ]] || wrong "updating Stage"
    install --stage --back || wrong "Stage going back"
    [[ "$(cat "$stage/home.v1.db")" == old && "$(version "$applications/localGPT Home Stage.app")" == old ]] || wrong "Stage going back"
    for step in $(seq 200); do
        FAIL_AT=$step HOW=kill install --stage || true
        if (( $(cat "$root/count") < step )); then break; fi
        [[ "$(real)" == "$before" ]] || wrong "Stage killed at $step changed the real Home"
    done
    [[ "$(real)" == "$before" ]] || wrong "Stage changed the real Home"
done
prepare installed; mkdir -p "$stage"; echo old > "$stage/home.v1.db"; install || wrong "an install beside Stage"
[[ "$(cat "$stage/home.v1.db")" == old && ! -e "$stage copies" ]] || wrong "the real Home changed Stage"
echo "Stage and the real Home left each other alone."

# Other things beside the app and the data, with names like those this script used or might use
siblings() {
    local item end
    for item in "$applications/localGPT Home.app" "$data"; do
        for end in new old 0123456789abcdef0123456789abcdef.new 0123456789abcdef0123456789abcdef.old; do
            if [[ "$1" == make ]]; then mkdir "$item.$end"; echo mine > "$item.$end/sentinel"; fi
            [[ "$(cat "$item.$end/sentinel")" == mine ]] || wrong "$2: $item.$end is gone"
        done
    done
}
prepare installed; siblings make; refused "no earlier version" --back; siblings check "a refused --back"
install || wrong "an install beside others"; siblings check "an install"
install --back || wrong "a return beside others"; siblings check "a return"
[[ "$(now)" == old/old ]] || wrong "a return beside others"
for how in fail kill interrupt; do for option in "" --back; do for step in $(seq 200); do
    prepare installed
    if [[ -n "$option" ]]; then install; fi
    siblings make
    FAIL_AT=$step HOW=$how install $option || true
    if (( $(cat "$root/count") < step )); then break; fi
    siblings check "$option $how at $step"
    install || true
    siblings check "$option $how at $step, next run"
done; done; done
# A journal that this script didn't write
token=0123456789abcdef0123456789abcdef
app="$applications/localGPT Home.app"
for text in "" "x" "$token|moving|end" "$token|moving|no:$data|end" "$token|moving|yes:$data|end" "$token|moving|no:$data" "$token|moving|no:$data|" \
    "$token|moving|yes:$app" "$token|moving|yes:$app|no:$data" "$token|moving|yes:$app|yes:$app|end" "$token|moving|no:$data|no:$app|end" "$token|moving|no:$data|no:$data|end" \
    "$token|moving|yes:$app|yes:$data|yes:$data|end" "$token|moving|yes:$root/outside|end" "$token|moving|yes:$app|yes:$data/../other|end" \
    "../../x|moving|yes:$app|end" "$token|other|yes:$app|end" "$token|done|yes:$app|end|end" "$token|moving|yes:$app|end|x"; do for ending in '\n' ''; do
    if [[ -z "$ending" && "$text" == "" ]]; then continue; fi
    prepare installed; siblings make; mkdir "$copies"; echo "old, live" > "$data/home.v1.db"
    { printf '%s' "$text" | tr '|' '\n'; printf "$ending"; } > "$copies/swapping"
    for option in "" --back; do refused "isn't a list that this script wrote" $option; siblings check "the journal \"$text\""; done
    [[ -e "$copies/swapping" && "$(cat "$data/home.v1.db")" == "old, live" ]] || wrong "the journal \"$text\" changed something"
done; done
# A whole last line without its line break is cut off too.
prepare installed; mkdir "$copies"; printf '%s\nmoving\nno:%s\nend' "$token" "$app" > "$copies/swapping"; refused "isn't a list that this script wrote" --back
# One in the right form, but false: what is in place is kept.
for text in "no:$app" "yes:$app" "no:$app|no:$data" "yes:$app|no:$data" "no:$app|yes:$data" "yes:$app|yes:$data"; do for option in "" --back; do
    prepare installed; mkdir "$copies"; echo "old, live" > "$data/home.v1.db"
    printf '%s\nmoving\n%s\nend\n' "$token" "$text" | tr '|' '\n' > "$copies/swapping"
    install $option || true
    grep -rqsx "old, live" "$root/mac/home" || wrong "the false journal \"$text\" lost the live data"
    find "$root/mac" -name version -exec cat {} + | grep -x old >/dev/null || wrong "the false journal \"$text\" lost the live app"
done; done
echo "Left alone what it didn't make."

# Killed at every step, and then someone opens whatever app is in Applications and uses it before the next run.
used=0
for option in "" --back; do for next in "" --back; do for step in $(seq 200); do
    prepare installed
    if [[ -n "$option" ]]; then install; echo "new, later" > "$data/home.v1.db"; fi
    FAIL_AT=$step HOW=kill install $option || true
    if (( $(cat "$root/count") < step )); then break; fi
    # Between two moves there is no app to open.
    added=no
    if [[ -d "$app" ]]; then
        added=yes
        HOME="$root/mac/home" "$root/bin/open" "$app"
        [[ ! -e "$root/mac/home/refused" ]] || wrong "$option at $step: an app that can't use the data was in place"
        echo "$(version "$app"), live" > "$data/home.v1.db"
        used=$((used + 1))
    fi
    status=0; install $next || status=$?
    case="${option:-install} killed at $step, Home used, then ${next:-install}"
    if (( status != 0 )); then grep -q "no earlier version" "$root/log" || wrong "$case"; fi
    settled "$case" end
    [[ "$(now)" == old/old || "$(now)" == new/new ]] || wrong "$case: $(now)"
    if [[ "$added" == yes ]]; then grep -rqs ", live" "$root/mac/home" || wrong "$case: what was added is gone"; fi
    if [[ -n "$option" ]]; then grep -rqsx "new, later" "$root/mac/home" || grep -rqsx "new, live" "$root/mac/home" || wrong "$case: the newer data is gone"; fi
    if [[ -e "$copies/last" ]]; then
        kept="$(cat "$copies/last")"
        [[ "$(version "$kept/localGPT Home.app")" == "$(cut -d, -f1 "$kept/data/home.v1.db")" ]] || wrong "$case: the way back isn't a pair"
    fi
done; done; done
echo "Kept what was added in Home after a kill, at $used points."

prepare installed
if SILENT=1 install; then wrong "an app that doesn't answer was reported as working"; fi
if SILENT=1 install --back; then wrong "an app that doesn't answer was reported as working"; fi
[[ -e "$copies/last" && "$(now)" == old/old ]] || wrong "going back can't be tried again"
install --back; [[ ! -e "$copies/last" && "$(now)" == old/old ]] || wrong "going back a second time"
rm -rf "$root/mac"; prepare installed; rm -rf "$data" "$applications/localGPT Home.app"
mkdir "$data"; sed -i.bak 's/^\[\[ "\$app".*$/:/' "$root/bin/open"; install || wrong "a first install"; [[ "$(version "$applications/localGPT Home.app")" == new ]]
echo "An app that doesn't answer keeps its way back, and a first install works."
