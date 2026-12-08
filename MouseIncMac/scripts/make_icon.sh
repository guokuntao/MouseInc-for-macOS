#!/bin/bash
# 生成 Resources/AppIcon.icns —— 从代码绘制的 1024 图标缩放成 iconset
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"

echo "▸ 绘制 1024 母版…"
swift "$ROOT/scripts/make_icon.swift" "$TMP/icon_1024.png" >/dev/null

echo "▸ 生成各尺寸…"
for s in 16 32 64 128 256 512; do
  sips -z $s $s "$TMP/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$TMP/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done

echo "▸ 打包 icns…"
iconutil -c icns "$ICONSET" -o "$ROOT/Resources/AppIcon.icns"
rm -rf "$TMP"

echo "✓ 完成: $ROOT/Resources/AppIcon.icns"
file "$ROOT/Resources/AppIcon.icns"
