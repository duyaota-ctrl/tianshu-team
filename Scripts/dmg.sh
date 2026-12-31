#!/bin/sh
# Package only the app built from this checkout. Never include the rest of dist/.
set -eu
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Artwork/Info.plist)
if ! printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' ||
   [ "$#" -gt 1 ] || [ "${1-v$version}" != "v$version" ]; then
    echo "发布标签应与 Info.plist 一致，当前应为 v$version" >&2
    exit 64
fi
./Scripts/build.sh --universal
work=$(mktemp -d "dist/.image.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/volume"
ditto "dist/天枢 Team.app" "$work/volume/天枢 Team.app"
ln -s /Applications "$work/volume/Applications"
cat > "$work/volume/安装说明.txt" <<'EOF'
天枢 Team  ·  macOS 13 及以上
支持 Apple 芯片与 Intel Mac。

1. 把「天枢 Team」拖到 Applications 文件夹。
2. 推出磁盘映像，再从「应用程序」打开「天枢 Team」。
3. 点击「添加第一个环境」，填写自己的 SSH 别名。程序不附带任何主机凭据。

本版仅有本地签名，未经 Apple 公证。如系统提示无法验证开发者，请先核对来源和校验值。
https://support.apple.com/zh-cn/102445
EOF
name=Tianshu-Team-universal.dmg
hdiutil create -quiet -fs HFS+ -format UDZO -volname "Tianshu Team $version" \
    -srcfolder "$work/volume" "$work/$name"
(cd "$work" && shasum -a 256 "$name" > "$name.sha256")
./Scripts/verify-dmg.sh "$work/$name" "$version"
mv "$work/$name" "$work/$name.sha256" dist/
printf '已验证安装包  %s/dist/%s\n' "$PWD" "$name"
