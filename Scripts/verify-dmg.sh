#!/bin/sh
# Verify a trusted release candidate in a private mount, then test a copied app.
set -eu
cd "$(dirname "$0")/.."
image=$1
version=$2
name=$(basename "$image")
test "$name" = Tianshu-Team-universal.dmg
(cd "$(dirname "$image")" && test "$(shasum -a 256 "$name")" = "$(cat "$name.sha256")")
hdiutil verify -quiet "$image"

work=$(mktemp -d)
mounted=false
cleanup() {
    if [ "$mounted" = true ]; then
        hdiutil detach -quiet "$work/volume" || exit 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/volume"
hdiutil attach -readonly -nobrowse -quiet -mountpoint "$work/volume" "$image"
mounted=true
test "$(readlink "$work/volume/Applications")" = /Applications
test -s "$work/volume/安装说明.txt"
app="$work/天枢 Team.app"
ditto "$work/volume/天枢 Team.app" "$app"
hdiutil detach -quiet "$work/volume"
mounted=false

plist="$app/Contents/Info.plist"
test "$(plutil -extract CFBundleIdentifier raw "$plist")" = dev.tianshu.team
test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$version"
codesign --verify --strict --deep --all-architectures "$app"
for product in TianshuTeam tianshu; do
    target="$app/Contents/MacOS/$product"
    test -x "$target"
    lipo "$target" -verify_arch arm64 x86_64
    codesign --verify --strict --all-architectures "$target"
done
resources="$app/Contents/Resources"
cmp LICENSE "$resources/LICENSE"
cmp ThirdParty/SwiftTerm-LICENSE.txt "$resources/SwiftTerm-LICENSE.txt"
test -s "$resources/TianshuStar.icns"
test -s "$resources/SwiftTerm_SwiftTerm.bundle/Shaders.metal"
TIANSHU_CONFIG="$PWD/Examples/environments.example.json" "$app/Contents/MacOS/tianshu" validate
swift Tests/Launch.swift "$app"
echo 'PASS: checksum, DMG, app copy, version, signatures, arm64 + x86_64, resources and CLI'
