#!/bin/sh
# Build locally, without copying profile files or changing an installed app.
set -eu
cd "$(dirname "$0")/.."
umask 077
swift build -c release
bin=$(swift build -c release --show-bin-path)
mkdir -p dist
stage=$(mktemp -d "dist/.package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="天枢 Team.app"
app="$stage/$bundle"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Artwork/Info.plist "$app/Contents/"
cp "$bin/TianshuTeam" "$bin/tianshu" "$app/Contents/MacOS/"
cp Artwork/TianshuStar.icns LICENSE ThirdParty/SwiftTerm-LICENSE.txt "$app/Contents/Resources/"
ditto "$bin/SwiftTerm_SwiftTerm.bundle" "$app/Contents/Resources/SwiftTerm_SwiftTerm.bundle"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/MacOS/tianshu"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
if [ -e "dist/$bundle" ]; then
    test "$(plutil -extract CFBundleIdentifier raw "dist/$bundle/Contents/Info.plist")" = dev.tianshu.team
    mv "dist/$bundle" "$stage/previous.app"
fi
if ! mv "$app" "dist/$bundle"; then
    if [ -d "$stage/previous.app" ]; then mv "$stage/previous.app" "dist/$bundle"; fi
    exit 1
fi
ln -sfn "$bundle/Contents/MacOS/tianshu" dist/tianshu
printf '桌面版  %s/dist/%s\n命令行  %s/dist/tianshu\n' "$PWD" "$bundle" "$PWD"
