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
stand_in open 'app="$(cat "$1/version")"; file="$HOME/Library/Application Support/localGPT Home/home.v1.db"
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
    { echo 'set -e; app=".build/localGPT Home.app"; rm -rf "$app"; mkdir -p "$app/Contents/MacOS"; echo new > "$app/version"'
      echo 'printf "#!/bin/bash\nexit \"\${REFUSE:-0}\"\n" > "$app/Contents/MacOS/localGPT Home"; chmod +x "$app/Contents/MacOS/localGPT Home"'; } > "$root/mac/repo/scripts/build-home.sh"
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
    [[ ! -e "$copies/swapping" ]] || wrong "$1: a swap was left open"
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
        install $option || wrong "$case: the next run failed"
        settled "$case, next run"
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
for text in "" "x" "$token|moving" "$token|moving|yes:$root/outside" "$token|moving|yes:$data/../other" "../../x|moving|yes:$data" "$token|other|yes:$data" "$token|done|yes:$data|yes:$data|yes:$data"; do
    prepare installed; siblings make; mkdir "$copies"
    printf '%s\n' "$text" | tr '|' '\n' > "$copies/swapping"
    for option in "" --back; do refused "isn't a list that this script wrote" $option; siblings check "the journal \"$text\""; done
    [[ -e "$copies/swapping" ]] || wrong "the journal \"$text\" is gone"
done
echo "Left alone what it didn't make."

prepare installed
if SILENT=1 install; then wrong "an app that doesn't answer was reported as working"; fi
if SILENT=1 install --back; then wrong "an app that doesn't answer was reported as working"; fi
[[ -e "$copies/last" && "$(now)" == old/old ]] || wrong "going back can't be tried again"
install --back; [[ ! -e "$copies/last" && "$(now)" == old/old ]] || wrong "going back a second time"
rm -rf "$root/mac"; prepare installed; rm -rf "$data" "$applications/localGPT Home.app"
mkdir "$data"; sed -i.bak 's/^\[\[ "\$app".*$/:/' "$root/bin/open"; install || wrong "a first install"; [[ "$(version "$applications/localGPT Home.app")" == new ]]
echo "An app that doesn't answer keeps its way back, and a first install works."
