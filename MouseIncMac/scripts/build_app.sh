#!/bin/bash
# 构建 MouseInc.app —— 把原版 Vue 设置界面（dist）打进 app 包
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WEB_SRC="${1:-$ROOT/../repo/dist}"
APP="$ROOT/build/MouseInc.app"

if [ ! -f "$WEB_SRC/index.html" ]; then
  echo "✗ 找不到前端产物: $WEB_SRC/index.html"
  echo "  请先在仓库里执行 npm install && npm run build"
  exit 1
fi

echo "▸ 编译（release）…"
cd "$ROOT"
swift build -c release --disable-sandbox

# 通用二进制：本机是 arm64 时再补一份 x86_64，lipo 合成。
# UNIVERSAL=0 可跳过（只用本机架构，构建更快）。
SLICES=("$ROOT/.build/release/MouseIncMac")
if [ "${UNIVERSAL:-1}" = "1" ] && [ "$(uname -m)" = "arm64" ]; then
  echo "▸ 编译 x86_64（Intel 兼容）…"
  if swift build -c release --triple x86_64-apple-macosx13.0 \
       --scratch-path "$ROOT/.build-x86" --disable-sandbox >/dev/null 2>&1; then
    SLICES+=("$ROOT/.build-x86/x86_64-apple-macosx/release/MouseIncMac")
  else
    echo "  ⚠️  x86_64 编译失败，只打包 arm64"
  fi
fi

OLD_HASH=""
if [ -d "$APP" ]; then
  OLD_HASH=$(codesign -dv --verbose=4 "$APP" 2>&1 | awk -F= '/^CDHash=/{print $2}')
fi

echo "▸ 组装 app bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
if [ "${#SLICES[@]}" -gt 1 ]; then
  lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/MouseIncMac"
else
  cp "${SLICES[0]}" "$APP/Contents/MacOS/MouseIncMac"
fi
chmod +x "$APP/Contents/MacOS/MouseIncMac"
echo "  架构: $(lipo -archs "$APP/Contents/MacOS/MouseIncMac" 2>/dev/null || echo unknown)"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# 前端静态资源
cp -R "$WEB_SRC"/. "$APP/Contents/Resources/web/"

# 图标（有就用）
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$APP/Contents/Info.plist" >/dev/null 2>&1 \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
fi

echo "▸ ad-hoc 签名…"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "  (签名跳过，未安装 Xcode 命令行工具也可以运行)"

echo "✓ 完成: $APP"
echo "  打开: open \"$APP\""

NEW_HASH=$(codesign -dv --verbose=4 "$APP" 2>&1 | awk -F= '/^CDHash=/{print $2}')
if [ -n "$OLD_HASH" ] && [ -n "$NEW_HASH" ] && [ "$OLD_HASH" != "$NEW_HASH" ]; then
  echo ""
  echo "⚠️  签名指纹已变化（ad-hoc 签名每次构建都会变），macOS 会因此撤销「辅助功能」授权。"
  echo "   若手势失效：系统设置 → 隐私与安全性 → 辅助功能，把 MouseInc 取消勾选再重新勾上。"
fi
echo "  首启会提示授予「辅助功能」权限，授权后重启本 app 即可生效。"
