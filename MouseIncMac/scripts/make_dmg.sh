#!/bin/bash
# 打包 macOS 安装包：拖拽安装的 DMG + 双击安装的 PKG
#
# 用法：
#   bash scripts/make_dmg.sh                 # 用 ../repo/dist 作为前端产物
#   bash scripts/make_dmg.sh /path/to/dist   # 指定前端构建目录
#   bash scripts/make_dmg.sh --no-pkg        # 只出 DMG
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/MouseInc.app"
DIST="$ROOT/dist"
PLIST="$ROOT/Resources/Info.plist"

WEB_SRC="$ROOT/../repo/dist"
MAKE_PKG=1
for arg in "$@"; do
  case "$arg" in
    --no-pkg) MAKE_PKG=0 ;;
    *) WEB_SRC="$arg" ;;
  esac
done

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
BASE="MouseInc-${VERSION}"

echo "▸ 构建 app（版本 ${VERSION}）…"
bash "$ROOT/scripts/build_app.sh" "$WEB_SRC" | sed 's/^/  /'

rm -rf "$DIST"
mkdir -p "$DIST"

# ---------- PKG ----------
if [ "$MAKE_PKG" = "1" ]; then
  echo "▸ 生成 PKG…"
  pkgbuild --component "$APP" \
           --install-location /Applications \
           --identifier com.mouseinc.mac \
           --version "${VERSION}" \
           --quiet "$DIST/$BASE.pkg"
  echo "  ✓ $DIST/$BASE.pkg"
fi

# ---------- DMG ----------
echo "▸ 准备 DMG 内容…"
WORK="$(mktemp -d)"
STAGE="$WORK/stage"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/安装说明.txt" <<'TXT'
MouseInc for macOS —— 安装说明
================================

方式一（推荐，拖拽）
  1. 把左边的 MouseInc 拖到右边的「应用程序」文件夹。
  2. 打开「应用程序」，找到 MouseInc，右键 → 打开。
     （ad-hoc 签名未公证，首次必须右键打开，直接双击会被系统拦下。）
  3. 系统提示「无法验证开发者」时，再点一次「打开」。
  4. 首次启动会请求「辅助功能」权限：系统设置 → 隐私与安全性 → 辅助功能，
     勾选 MouseInc，然后退出并重开本 App。
  5. 菜单栏出现一个鼠标图标即启动成功。

方式二（一键脚本）
  双击「安装到应用程序.command」，按提示输入开机密码即可自动安装并授权清理。

如果提示「已损坏，无法打开」
  打开「终端」，执行：
      sudo xattr -rd com.apple.quarantine /Applications/MouseInc.app
  然后再打开 App。

卸载
  退出菜单栏里的 MouseInc，把 /Applications/MouseInc.app 拖到废纸篓。
  配置文件在 ~/Library/Application Support/MouseIncMac/，需要彻底清除时一并删除。

系统要求
  macOS 13 Ventura 及以上，Apple Silicon / Intel 均可。
TXT

cat > "$STAGE/安装到应用程序.command" <<'CMD'
#!/bin/bash
# 一键安装：复制到 /Applications、去除隔离属性、启动
set -u
cd "$(dirname "$0")" || exit 1
SRC="$(pwd)/MouseInc.app"
DST="/Applications/MouseInc.app"

clear
echo "MouseInc 安装程序"
echo "================="

if [ ! -d "$SRC" ]; then
  echo "✗ 找不到 MouseInc.app，请把本脚本和 App 放在同一目录。"
  read -r -p "按回车退出…" _
  exit 1
fi

echo "▸ 退出正在运行的 MouseInc…"
pkill -f "/Applications/MouseInc.app/Contents/MacOS/MouseIncMac" 2>/dev/null

echo "▸ 复制到 /Applications（可能需要输入开机密码）…"
rm -rf "$DST"
if ! cp -R "$SRC" /Applications/ 2>/dev/null; then
  sudo rm -rf "$DST"
  sudo cp -R "$SRC" /Applications/ || { echo "✗ 复制失败"; read -r -p "按回车退出…" _; exit 1; }
fi

echo "▸ 去除隔离属性…"
xattr -rd com.apple.quarantine "$DST" 2>/dev/null

echo "▸ 启动…"
open "$DST"

echo ""
echo "✓ 安装完成。首次启动请在弹窗里授予「辅助功能」权限："
echo "  系统设置 → 隐私与安全性 → 辅助功能 → 勾选 MouseInc"
echo ""
read -r -p "按回车关闭本窗口…" _
CMD
chmod +x "$STAGE/安装到应用程序.command"

echo "▸ 生成只读 DMG…"
hdiutil create -volname "$BASE" -srcfolder "$STAGE" -ov -format UDZO \
  -fs HFS+ "$DIST/$BASE.dmg" >/dev/null
echo "  ✓ $DIST/$BASE.dmg"

rm -rf "$WORK"

# ---------- 校验 ----------
echo ""
echo "▸ 校验产物…"
hdiutil verify "$DIST/$BASE.dmg" 2>&1 | tail -1 | sed 's/^/  /'
[ "$MAKE_PKG" = "1" ] && pkgutil --check-signature "$DIST/$BASE.pkg" 2>&1 | sed -n '1,2p' | sed 's/^/  /'

echo ""
echo "✓ 完成，产物在 $DIST"
ls -lh "$DIST" | tail -n +2 | awk '{printf "  %-28s %s\n", $9, $5}'
echo ""
echo "  签名方式：ad-hoc（无 Developer ID），安装后首次需右键打开。"
