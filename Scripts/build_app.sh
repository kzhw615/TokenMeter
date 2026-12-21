#!/bin/bash
# 构建 TokenMeter.app（菜单栏应用）与 tokenmeter CLI
# 用法: ./Scripts/build_app.sh [版本号]   （默认读取仓库根目录的 VERSION）
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-$(<VERSION)}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "版本号应为三段数字，例如 0.21.8" >&2
    exit 1
fi

echo "==> swift build -c release"
swift build -c release

BUILD=.build/release
OUT=build
APP="$OUT/TokenMeter.app"

rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BUILD/TokenMeterApp" "$APP/Contents/MacOS/TokenMeter"
cp "$BUILD/tokenmeter" "$OUT/tokenmeter"
# 同时把 CLI 放进 App 包：用户从 Release 拖进「应用程序」后也能直接调用。
# 注意不能放在 Contents/MacOS/ 下：macOS 文件系统大小写不敏感，
# tokenmeter 会覆盖主程序 TokenMeter（曾导致包内主程序被替换成 CLI）。
cp "$BUILD/tokenmeter" "$APP/Contents/Resources/tokenmeter"
cp Assets/TokenMeter.icns "$APP/Contents/Resources/"
# SwiftPM 资源包（harness 品牌图标等）
if [ -d "$BUILD/TokenMeter_TokenMeterApp.bundle" ]; then
    cp -R "$BUILD/TokenMeter_TokenMeterApp.bundle" "$APP/Contents/Resources/"
fi
cp Assets/menubar_icon.png Assets/menubar_icon@2x.png "$APP/Contents/Resources/"
cp Assets/menubar_flame@2x.png "$APP/Contents/Resources/"
# 猛燃和爆燃分别提供面板与大图标两种火星画稿。
cp Assets/menubar_flame_{calm,warm,hot,inferno,inferno_big,blast,blast_big}@2x.png "$APP/Contents/Resources/"
cp Assets/Flame-LICENSE.txt "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>TokenMeter</string>
    <key>CFBundleDisplayName</key>
    <string>TokenMeter</string>
    <key>CFBundleIdentifier</key>
    <string>local.tokenmeter.menubar</string>
    <key>CFBundleExecutable</key>
    <string>TokenMeter</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>{{VERSION}}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
    <key>CFBundleIconFile</key>
    <string>TokenMeter</string>
    <key>NSHumanReadableCopyright</key>
    <string>Local-only token meter</string>
</dict>
</plist>
PLIST
sed -i '' "s/{{VERSION}}/$VERSION/" "$APP/Contents/Info.plist"
# 签名身份：优先用固定身份（TCC 授权可跨版本保留），否则退回 ad-hoc。
# ad-hoc 每次构建 cdhash 都会变，导致「屏幕录制」权限每次更新后失效。
IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q "TokenMeter Self-Signed"; then
        IDENTITY="TokenMeter Self-Signed"
    else
        IDENTITY="-"
    fi
fi
echo "==> 签名身份: $IDENTITY"
codesign --force --deep --sign "$IDENTITY" "$APP" >/dev/null 2>&1 || echo "⚠️  签名失败（$IDENTITY）"

echo "==> done: $APP 和 $OUT/tokenmeter"
echo "    运行: open $APP   或   $OUT/tokenmeter report"
