#!/bin/bash
# Builds ent.app.
#   ./build.sh            generate the project and build Release into build/ent.app
#   ./build.sh test       run the unit tests
#   ./build.sh install    build, copy to /Applications, link the `ent` command and open it
#   ./build.sh icon       redraw the app icon into the asset catalog
set -euo pipefail
cd "$(dirname "$0")"

# Use Xcode even when the active developer directory is the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" != *Xcode*.app* && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

if ! command -v xcodegen >/dev/null; then
    echo "XcodeGen is missing: brew install xcodegen" >&2
    exit 1
fi

DERIVED="build/DerivedData"

draw_icon() {
    local set="Sources/ent/Assets.xcassets/AppIcon.appiconset"
    local master
    master="$(mktemp -d)/icon-1024.png"
    swift Scripts/make_icon.swift "$master"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$master" --out "$set/icon_${size}x${size}.png" >/dev/null
        local double=$((size * 2))
        sips -z "$double" "$double" "$master" --out "$set/icon_${size}x${size}@2x.png" >/dev/null
    done
    echo "icon written to $set"
}

case "${1:-build}" in
    icon)
        draw_icon
        exit 0
        ;;
    test)
        xcodegen generate --quiet
        xcodebuild test -project ent.xcodeproj -scheme ent -destination 'platform=macOS,arch=arm64' \
            -derivedDataPath "$DERIVED" -quiet
        echo "tests passed"
        exit 0
        ;;
    build | install) ;;
    *)
        echo "usage: $0 [build|test|install|icon]" >&2
        exit 2
        ;;
esac

xcodegen generate --quiet
xcodebuild build -project ent.xcodeproj -scheme ent -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" -quiet
rm -rf build/ent.app
cp -R "$DERIVED/Build/Products/Release/ent.app" build/ent.app
echo "built build/ent.app"

if [[ "${1:-build}" == "install" ]]; then
    osascript -e 'tell application id "local.ent.mac" to quit' >/dev/null 2>&1 || true
    rm -rf /Applications/ent.app
    cp -R build/ent.app /Applications/ent.app
    echo "installed /Applications/ent.app"
    # The `ent` command: a link into the app, so it always matches the installed version.
    mkdir -p "$HOME/.local/bin"
    ln -sf /Applications/ent.app/Contents/Resources/ent "$HOME/.local/bin/ent"
    echo "linked $HOME/.local/bin/ent"
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) echo "add ~/.local/bin to PATH to use the ent command" ;;
    esac
    open /Applications/ent.app
fi
