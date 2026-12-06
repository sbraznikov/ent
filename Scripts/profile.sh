#!/bin/bash
# Measures the cost of everyday actions in an optimised build with the self-test compiled in
# (SELFTEST), against a throwaway data folder with a 200 000-line Markdown buffer.
# The Release build in /Applications is not touched and never contains the self-test.
set -uo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" != *Xcode*.app* && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

xcodegen generate --quiet
xcodebuild build -project ent.xcodeproj -scheme ent -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath build/ProfileData \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS=SELFTEST -quiet || exit 1
APP="build/ProfileData/Build/Products/Release/ent.app"

WORK="$(mktemp -d)"
DATA="$WORK/data"
mkdir -p "$DATA"
python3 -I -c '
import sys
lines = []
for i in range(200_000):
    if i % 40 == 0: lines.append(f"## Section {i}")
    elif i % 40 == 1: lines.append("```swift")
    elif i % 40 == 4: lines.append("```")
    elif i % 7 == 0: lines.append(f"- [x] task {i} with **bold** and `code`")
    else: lines.append(f"line {i} with some *words*, a link https://example.com/{i} and more text")
open(sys.argv[1], "w").write("\n".join(lines))
' "$DATA/buffer.md"
echo '{"font":"mono","fontSize":14}' > "$DATA/settings.json"
echo "buffer: $(du -h "$DATA/buffer.md" | cut -f1), $(wc -l < "$DATA/buffer.md") lines"

open -n -W --env ENT_DATA_DIR="$DATA" "$APP" --args -EntSelfTest profile -EntSelfTestReport "$WORK/profile.txt"
cat "$WORK/profile.txt"
grep -q '^FAIL' "$WORK/profile.txt" && STATUS=1 || STATUS=0
rm -rf "$WORK"
exit $STATUS
