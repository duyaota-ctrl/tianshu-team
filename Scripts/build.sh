#!/bin/sh
# Build locally, without copying profile files or changing an installed app.
set -eu
cd "$(dirname "$0")/.."
umask 077
case "${1:-}" in
    ""|--universal) ;;
    *) echo "用法: $0 [--universal]" >&2; exit 64 ;;
esac
swift build -c release --force-resolved-versions
bin=$(swift build -c release --show-bin-path)
mkdir -p dist
stage=$(mktemp -d "dist/.package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="天枢 Team.app"
app="$stage/$bundle"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Artwork/Info.plist "$app/Contents/"
if [ "${1:-}" = --universal ]; then
    case "$(uname -m)" in
        arm64) other=x86_64 ;;
        x86_64) other=arm64 ;;
        *) echo "不支持此构建主机" >&2; exit 1 ;;
    esac
    minOS=$(plutil -extract LSMinimumSystemVersion raw Artwork/Info.plist)
    triple="$other-apple-macosx$minOS"
    swift build -c release --force-resolved-versions --triple "$triple"
    second=$(swift build -c release --triple "$triple" --show-bin-path)
    for product in TianshuTeam tianshu; do
        target="$app/Contents/MacOS/$product"
        lipo -create "$bin/$product" "$second/$product" -output "$target"
        lipo "$target" -verify_arch arm64 x86_64
    done
else
    cp "$bin/TianshuTeam" "$bin/tianshu" "$app/Contents/MacOS/"
fi
cp Artwork/TianshuStar.icns LICENSE ThirdParty/SwiftTerm-LICENSE.txt "$app/Contents/Resources/"
ditto "$bin/SwiftTerm_SwiftTerm.bundle" "$app/Contents/Resources/SwiftTerm_SwiftTerm.bundle"
plutil -lint "$app/Contents/Info.plist"
chmod -R go+rX "$app"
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
