#!/bin/bash
# Runs the Debug build against a throwaway data folder and drives it from inside
# (see Sources/ent/App/SelfTest.swift). The real buffer is never touched.
set -uo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" != *Xcode*.app* && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

xcodegen generate --quiet
xcodebuild build -project ent.xcodeproj -scheme ent -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData -quiet || exit 1
APP="build/DerivedData/Build/Products/Debug/ent.app"

WORK="$(mktemp -d)"
DATA="$WORK/data"
mkdir -p "$DATA"
FAILED=0

run_phase() {  # phase, wait-for-exit
    local phase="$1" report="$WORK/$1.txt"
    rm -f "$report"
    if [[ "$2" == wait ]]; then
        open -n -W --env ENT_DATA_DIR="$DATA" "$APP" --args -EntSelfTest "$phase" -EntSelfTestReport "$report"
    else
        open -n --env ENT_DATA_DIR="$DATA" "$APP" --args -EntSelfTest "$phase" -EntSelfTestReport "$report"
    fi
}

show() {  # phase
    local report="$WORK/$1.txt"
    echo "== $1"
    if [[ ! -f "$report" ]]; then echo "FAIL no report"; FAILED=1; return; fi
    grep -v '^INFO menus:' "$report"
    grep -q '^FAIL' "$report" && FAILED=1
}

expect() {  # name, condition result
    if [[ "$2" == 0 ]]; then echo "PASS $1"; else echo "FAIL $1"; FAILED=1; fi
}

# 1. Main checks, then quit.
printf 'first line\nsecond line' > "$DATA/buffer.md"
echo '{"font":"system","cursor":5}' > "$DATA/settings.json"
run_phase main wait
show main
echo "== files after quit"
[[ "$(cat "$DATA/buffer.md")" == "Привет Grüße hello 👋" ]]; expect "buffer.md written on quit (UTF-8)" $?
grep -q '"continuousSpellChecking" : false' "$DATA/settings.json"; expect "spelling switch saved" $?
grep -q '"font" : "mono"' "$DATA/settings.json"; expect "font saved" $?
grep -q '"fontSize" : 16' "$DATA/settings.json"; expect "font size saved" $?
[[ -f "$DATA/exported.md" ]]; expect "⌘S wrote exported.md" $?

# 2. Relaunch: everything comes back.
run_phase relaunch wait
show relaunch

# 2b. Undo and Clear, one step per main loop pass. Runs on a copy of the data.
cp -R "$DATA" "$WORK/data-main"
run_phase undo wait
show undo
rm -rf "$DATA" && mv "$WORK/data-main" "$DATA"

# 3. Type, then kill -9 one second later.
run_phase type nowait
for _ in $(seq 1 40); do [[ -f "$WORK/type.txt" ]] && break; sleep 0.25; done
sleep 1
pkill -9 -f "$APP/Contents/MacOS/ent"
sleep 0.5
echo "== kill -9"
grep -q "typed before kill" "$DATA/buffer.md"; expect "text typed 1 s before kill -9 is on disk" $?

# 4. Unreadable buffer.
printf '\xff\xfe\x00\xc3\x28' > "$DATA/buffer.md"
run_phase broken wait
show broken
ls "$DATA" | grep -q '^buffer.md.broken-'; expect "unreadable buffer kept as buffer.md.broken-*" $?

# 5. Long buffer: scroll restore and typing speed.
# The scroll anchor is the start of line 2500.
python3 -I -c '
import sys, json
lines = [f"line {i} with some words to wrap and check" for i in range(5000)]
open(sys.argv[1], "w").write("\n".join(lines))
anchor = sum(len(line) + 1 for line in lines[:2500])
json.dump({"font": "system", "cursor": 100, "scrollAnchor": anchor, "scrollOffset": 0}, open(sys.argv[2], "w"))
' "$DATA/buffer.md" "$DATA/settings.json"
run_phase scroll wait
show scroll
echo "== files after scroll"
python3 -I -c 'import sys, json; s = json.load(open(sys.argv[1])); sys.exit(0 if s.get("scrollAnchor", 0) > 200000 else 1)' "$DATA/settings.json"
expect "scroll position saved as a text anchor near the end" $?

# 6. Opening a file and the default window size.
printf 'old buffer' > "$DATA/buffer.md"
echo '{"font":"mono"}' > "$DATA/settings.json"
run_phase open wait
show open

# 6b. Markdown editing.
printf '' > "$DATA/buffer.md"
echo '{"font":"mono"}' > "$DATA/settings.json"
run_phase markdown wait
show markdown

# 7. The ent command. The launch goes through open directly, so the app gets the throwaway
# data folder; later calls go through the script to the running copy.
printf 'old buffer' > "$DATA/buffer.md"
echo '{"font":"mono"}' > "$DATA/settings.json"
printf 'from the command line\n' > "$WORK/cli-1.txt"
printf 'second file\n' > "$WORK/cli-2.txt"
rm -f "$WORK/cli.txt"
open -n --env ENT_DATA_DIR="$DATA" -a "$PWD/$APP" "$WORK/cli-1.txt" --args -EntSelfTest cli -EntSelfTestReport "$WORK/cli.txt"
wait_for() {  # line in the cli report
    for _ in $(seq 1 100); do grep -q "$1" "$WORK/cli.txt" 2>/dev/null && return 0; sleep 0.1; done
    return 1
}
CLI="Sources/CLI/ent"
if wait_for "READY file"; then
    (cd "$WORK" && ENT_APP="$OLDPWD/$APP" "$OLDPWD/$CLI" cli-2.txt)
fi
if wait_for "READY stdin"; then
    printf 'piped Привет 👋\n' | ENT_APP="$PWD/$APP" "$CLI"
fi
wait_for "^DONE"
show cli
"$CLI" --help | grep -q "ent FILE"; expect "ent --help" $?
"$CLI" "$WORK/missing.txt" 2>/dev/null; [[ $? == 1 ]]; expect "ent with a missing file fails" $?
"$CLI" a b >/dev/null 2>&1; [[ $? == 2 ]]; expect "ent with two files is a usage error" $?

rm -rf "$WORK"
echo
if [[ $FAILED == 0 ]]; then echo "selftest passed"; else echo "selftest FAILED"; exit 1; fi
