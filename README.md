# MouseInc for macOS

把 [MouseInc](https://github.com/shuax/MouseInc) 的鼠标手势体验带到 macOS 的菜单栏应用。

保留原版 MouseInc 的配置结构、Vue 设置界面和 WebSocket 通信协议，用 Swift + AppKit 重写 macOS 宿主：手势识别、边缘滚动、窗口操作、系统音量、亮度、快捷键、触发角、按键回显等都在本地完成，不依赖 Wine、虚拟机或浏览器插件。

[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-black?logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9-orange?logo=swift)](https://www.swift.org/)
[![Vue](https://img.shields.io/badge/Vue-3-42b883?logo=vue.js)](https://vuejs.org/)
[![UI](https://img.shields.io/badge/UI-Element%20Plus-409eff)](https://element-plus.org/)
[![License](https://img.shields.io/badge/license-follow%20upstream-lightgrey)](https://github.com/shuax/MouseInc)

> 状态：可用，但仍在快速迭代。项目使用 ad-hoc 签名，没有做 Apple 公证；每次重新构建后，macOS 可能要求重新授予「辅助功能」权限。

---

## 目录

- [项目简介](#项目简介)
- [截图](#截图)
- [功能特性](#功能特性)
- [支持矩阵](#支持矩阵)
- [安装（安装包）](#安装安装包)
- [从源码构建](#从源码构建)
- [使用指南](#使用指南)
- [配置与协议](#配置与协议)
- [动作参考](#动作参考)
- [技术架构](#技术架构)
- [开发与调试](#开发与调试)
- [目录结构](#目录结构)
- [常见问题](#常见问题)
- [已知限制](#已知限制)
- [路线图](#路线图)
- [贡献](#贡献)
- [许可证与致谢](#许可证与致谢)

---

## 项目简介

原版 MouseInc 是 Windows 软件。它的仓库 [shuax/MouseInc.Settings](https://github.com/shuax/MouseInc.Settings) 实际上只是设置界面：一个 Vue 3 + Vite 的 SPA，本身不执行任何手势动作。真正的 Windows 宿主通过本机 HTTP + WebSocket 把页面发给浏览器内核，页面再用一套很小的 JSON 协议读写配置。

本项目做的事情是：

- 用 Swift + AppKit 重写 macOS 宿主；
- 原样复用 Vue 设置界面，不重写 UI；
- 继续使用原版 `MouseInc.json` 的字段名和结构；
- 用 `CGEventTap` 实现右键手势、滚轮、热键等全局事件处理；
- 用 macOS 原生 API 实现窗口、音量、亮度、调度中心、截图等动作。

因此，原版配置可以较直接地迁移到 macOS 版；设置界面里的字段含义也尽量与 Windows 版保持一致。

---

## 截图

<p align="center">
  <img src="MouseIncMac/screenshots/gesture-list.png" width="820" alt="手势列表">
</p>

<p align="center">
  <img src="MouseIncMac/screenshots/gesture-settings.png" width="48%" alt="手势设置">
  <img src="MouseIncMac/screenshots/quick-switch.png" width="48%" alt="快速开关">
</p>

<p align="center">
  <img src="MouseIncMac/screenshots/volume-hud.png" width="36%" alt="音量 HUD">
  <img src="MouseIncMac/screenshots/gesture-tip.png" width="46%" alt="手势动作提示">
</p>

---

## 功能特性

- **菜单栏常驻**：`LSUIElement` 应用，不占 Dock；菜单可打开设置、重载配置、暂停手势、打开辅助功能设置、查看配置文件、切换开机启动、退出。
- **鼠标手势**：按住右键拖动，松开触发；支持方向序列、折线、斜线、方框、字母/曲线形状；内置 35 个手势模板。
- **每个手势可自选动作**：设置界面的「手势」列表里可直接编辑手势名称、启用状态和动作；动作下拉已替换为 macOS 实际支持的动作。
- **原版设置界面**：Vue 3 + Element Plus，多语言、深浅色主题、手势预览、配置编辑全部保留。
- **物理屏幕边缘滚动**：上/下/左/右四条屏幕物理边缘触发；支持滚动方向、按下动作、触发宽度和触发间隔。
- **系统级音量与亮度**：音量发送 macOS 系统媒体键，显示系统原生 HUD；亮度在内置屏走 DisplayServices，外接屏走 gamma 回退。
- **窗口操作**：最大化/再次触发还原、最小化、关闭、居中、移动到屏幕顶部、还原到记录尺寸。
- **快捷键与触发角**：全局热键、四角触发、Alt + 左键拖动窗口、Alt + 滚轮调音量。
- **按键回显与音效**：按键悬浮窗；音量反馈音；真实键盘按键音。
- **本地且不暴露**：设置服务只绑定 `127.0.0.1`，WebSocket 使用手写 RFC6455 实现，并做了路径穿越和帧长度校验。

---

## 支持矩阵

| 模块 | 状态 | 说明 |
| --- | --- | --- |
| 右键拖拽手势 + 轨迹绘制 + 结果提示 | 支持 | 方向序列与形状模板双路识别；结果提示固定在 Dock 上方居中；未识别显示「无效操作」 |
| 手势列表 / 通用动作 / 特定动作 / 排除列表 | 支持 | `MatchGlobal` / `MatchCustom` / `ExcludeList`；支持应用名、Bundle ID、可执行名匹配 |
| 设置界面（快速开关、手势、动作、i18n、主题） | 支持 | 原版前端；动作下拉改为 macOS 支持的动作 |
| 全局热键 `Hotkeys` | 支持 | 事件 Tap 内匹配，兼容原版 `Keys` 语法 |
| 触发角 `HotCorner` | 支持 | 四角、停留时间、冷却 |
| 边缘滚动 `WheelEdge` | 支持 | 四边物理边缘；默认切标签页 / 音量 / 亮度 / 调度中心 |
| 按键回显 `Keycast` | 支持 | 位置、颜色、字号、淡出可配 |
| Alt + 左键拖动窗口 `AltDrag` | 支持 | 通过辅助功能 API 移动窗口 |
| Alt + 滚轮调音量 `WheelAltControl` | 支持 | 发送系统媒体键，显示系统原生 HUD |
| 音量反馈 `VolumeControlSound` | 支持 | 主动调节音量/静音时播放内置合成音效 |
| 按键音效 `KeySound` | 支持 | 真实键盘按下时发声；合成按键不会回声 |
| 窗口动作 `Maximize/Minimize/Restore/Close/Center/Top` | 支持 | `Maximize` 首次铺满、再次触发还原；`Restore` 始终还原记录尺寸 |
| 截图 `Screenshot` | 部分 | `ToClipboard`、`ToFile` 调用 `screencapture`；`Stick` / `PiP` / `OCR` 未实现 |
| 复制增强 / 快捷菜单（双 Ctrl+C） | 未支持 | 开关保留但不生效 |
| 滚轮快切 `WheelSwitch`、滚轮穿透/自然滚动 | 未支持 | macOS 由系统接管 |
| CapsLock LED、输入法状态、快速跳转、忽略全屏 | 未支持 | Windows 专有 |
| 添加模式（画新手势自动建档） | 未支持 | 未识别手势只提示，不写配置 |
| 关闭相似窗口 `CloseSimilar` | 未支持 | macOS 无稳定的跨进程同类窗口概念 |
| 隐藏到托盘 `HideTray/ShowTray/ToggleTray` | 未支持 | macOS 菜单栏应用没有等价托盘窗口 |
| `Internal Exit/Pause/Reload/Config/Settings` | 支持 | 托盘类、`Icon`、`ClipboardMenu` 等未实现 |

> 设置界面里仍会显示部分 Windows 专有开关，这是为了不修改原版 UI。打开它们不会有副作用，但不会生效。

---

## 安装（安装包）

不想自己编译，直接下载打包好的安装包：

👉 **[下载最新版](https://github.com/guokuntao/MouseInc-for-macOS/releases/latest)**（`MouseInc-3.0.0.dmg` / `.pkg`）

安装包是 **通用二进制**（Apple Silicon + Intel），最低支持 macOS 13 Ventura。

### DMG（推荐）

1. 双击 `MouseInc-3.0.0.dmg` 挂载。
2. 把 `MouseInc` 拖进「应用程序」；或双击 `安装到应用程序.command` 一键安装（会自动复制、去除隔离属性并启动）。
3. 打开「应用程序」，**右键 → 打开** MouseInc，弹窗里再点「打开」。
4. 按提示授予辅助功能权限（见 [授予权限](#4-授予权限)）。

### PKG

双击 `MouseInc-3.0.0.pkg` 按向导安装到 `/Applications`。因为未做 Apple 公证，若提示「无法验证开发者」，到 **系统设置 → 隐私与安全性** 底部点「仍要打开」。

### 首次打开被拦下？

本项目使用 **ad-hoc 签名**（没有 Apple Developer ID，也未公证），macOS 默认会阻止首次运行：

- 优先用 **右键 → 打开**，这是最省事的方式。
- 如果提示「**已损坏，无法打开**」，说明被加上了隔离属性，执行：

  ```bash
  sudo xattr -rd com.apple.quarantine /Applications/MouseInc.app
  ```

  然后再打开。

> 自己用没问题，但不适合直接分发给不熟悉的用户——他们看到的是「已损坏」。要正式分发需购买 Developer ID 并做公证（notarization）。

---

## 从源码构建

### 环境要求

- macOS 13 Ventura 及以上
- Xcode Command Line Tools
- Node.js 22+ 与 npm（只在构建前端时需要）
- Apple Silicon 或 Intel Mac 均可从源码构建

### 目录约定

仓库根目录需要同时包含两个子目录：

```text
.
├── repo/          # 原版 Vue 设置界面（shuax/MouseInc.Settings）
└── MouseIncMac/   # macOS Swift 宿主
```

### 1. 构建前端

```bash
cd repo
npm install
npm run build
```

产物在 `repo/dist/`。

### 2. 构建 macOS App

```bash
cd ../MouseIncMac
chmod +x scripts/build_app.sh
./scripts/build_app.sh
```

脚本会：

1. `swift build -c release`
2. 若在 Apple Silicon 上，再编译一份 `x86_64`，用 `lipo` 合成 **通用二进制**（`UNIVERSAL=0` 可跳过，构建更快）
3. 组装 `build/MouseInc.app`，复制 `Resources/Info.plist` 与 `AppIcon.icns`
4. 把 `repo/dist` 复制进 `Contents/Resources/web`
5. 执行 ad-hoc 签名

图标由代码绘制，需要重新生成时：

```bash
./scripts/make_icon.sh        # 输出 Resources/AppIcon.icns
```

### 3. 打包安装包

```bash
./scripts/make_dmg.sh              # 同时产出 DMG + PKG
./scripts/make_dmg.sh --no-pkg     # 只出 DMG
```

产物在 `MouseIncMac/dist/`：

| 文件 | 说明 |
| --- | --- |
| `MouseInc-3.0.0.dmg` | 拖拽安装，内含 App、指向「应用程序」的快捷方式、安装说明、一键安装脚本 |
| `MouseInc-3.0.0.pkg` | 组件包，安装到 `/Applications`，适合批量分发 |

### 4. 安装并启动

```bash
cp -R build/MouseInc.app /Applications/
open /Applications/MouseInc.app
```

首次启动会自动打开设置界面，并提示授予辅助功能权限。

### 5. 授予权限

打开：

**系统设置 → 隐私与安全性 → 辅助功能 → 勾选 MouseInc**

授权后不需要重启，事件监听通常会在 5 秒内自动生效。日志里出现下面这行即表示成功：

```text
✅ 事件 Tap 已安装（手势功能生效）
```

> 重新构建会改变 ad-hoc 签名，macOS 可能撤销旧授权。到时在辅助功能列表里取消勾选 MouseInc，再重新勾选即可；必要时退出并重启 App。

---

## 使用指南

### 菜单栏菜单

| 菜单项 | 说明 |
| --- | --- |
| 打开设置… | 打开原版 Vue 设置界面 |
| 重新加载配置 | 重新读取 `MouseInc.json` |
| 暂停手势 / 恢复手势 | 临时停用事件处理 |
| 辅助功能权限设置… | 跳转系统设置 |
| 查看配置文件 | 在 Finder 中显示配置 |
| 开机启动 | 使用 `SMAppService` 注册/取消 |
| 退出 MouseInc | 退出应用 |

### 默认手势

| 手势 | 默认动作 |
| --- | --- |
| 上 `UP` | 复制 `Cmd+C` |
| 下 `DOWN` | 粘贴 `Cmd+V` |
| 左 `LEFT` | 后退 `Cmd+[` |
| 右 `RIGHT` | 前进 `Cmd+]` |
| 上下 `UP-DOWN` | 刷新 `Cmd+R` |
| U 型 `DOWN-RIGHT-UP`（下→右→上 `∪`） | 刷新页面 `Cmd+R` |
| 下上 `DOWN-UP` | 关闭标签 `Cmd+W` |
| 左右 `LEFT-RIGHT` | 新建标签 `Cmd+T` |
| 右上 `UP-RIGHT` | 最大化窗口 |
| 左下 `DOWN-LEFT` | 最小化窗口 |
| 右下 `DOWN-RIGHT` | 关闭窗口 |
| 画 `S` | 复制后搜索剪贴板内容 |

在 Safari / Chrome / Firefox / Edge / Arc 等浏览器中，默认另有：

| 手势 | 动作 |
| --- | --- |
| 上 `UP` | 页面顶部 `Cmd+Up` |
| 下 `DOWN` | 页面底部 `Cmd+Down` |

浏览器规则优先于通用手势，因此浏览器里上下滑不会再触发复制/粘贴。

### 手势匹配规则

- **方向手势**：把 `Sign` 规范化成 `U/D/L/R` 序列后**全等**匹配。`LD` 不会命中 `L`。
- **斜向手势**：`/ UP`、`/ DOWN`、`\ UP`、`\ DOWN` 是独立形状，不会被垂直 `UP` / `DOWN` 抢答。
- **形状手势**：读取 `Gestures[].Data` 的轨迹点，重采样、归一化后用 DTW 比对；`S`、圆圈、方框、字母形状走这条路。
- **起笔方向**：方向序列和斜向手势按起笔顺序匹配；`S`、圆圈这类形状允许反向起笔。所以 `∪`（`DOWN-RIGHT-UP`，下→右→上）与 `∩`（上→右→下）是两个不同手势，不会互相抢答。
- **长按不失效**：按住右键不松手时，停顿超时只尝试提前识别；若手势可能是更长手势的前半段，则继续等待，最终在松手时按完整轨迹判定。

### 可自定义参数

设置界面中的「手势」页可调整：

| 参数 | 含义 | 默认 |
| --- | --- | --- |
| `MouseGesture.Open` | 启用手势 | `true` |
| `StartDistance` | 起始触发距离 | `10` |
| `Sensitive` | 灵敏度 0–100，越大越灵敏 | `50` |
| `Timeout` | 停顿超时，毫秒 | `1000` |
| `DrawColor` | 轨迹颜色 | `#E47542` |
| `DrawTrace` | 是否绘制轨迹 | `true` |
| `DrawResult` | 是否显示结果 | `true` |
| `TraceWidth` | 轨迹宽度 | `3` |
| `FontSize` | 提示字号 | `22` |
| `RestoreEvent` | 未识别时是否补发右键菜单 | `false` |

### 边缘滚动

四边都是**屏幕物理边缘**的窄条，不是窗口边缘。顶部包含菜单栏最上方，底部包含 Dock 最下方。

| 边缘 | 默认向上滚 | 默认向下滚 | 按下中键 |
| --- | --- | --- | --- |
| 上 | `Ctrl+Shift+Tab` 上一个标签 | `Ctrl+Tab` 下一个标签 | 无 |
| 下 | 调度中心 | 调度中心 | 无 |
| 左 | 音量 +5 | 音量 -5 | 静音切换 |
| 右 | 亮度 +5 | 亮度 -5 | 无 |

可在设置界面调整：

| 参数 | 含义 | 默认 |
| --- | --- | --- |
| `WheelEdge.Open` | 启用边缘滚动 | `true` |
| `WheelEdge.EdgeWidth` | 触发区宽度，像素 | `6` |
| `WheelEdge.Throttle` | 连续触发间隔，毫秒 | `60` |
| `UpActions` / `DownActions` | 向上/向下滚动作 | 见上表 |
| `PressActions` | 中键按下动作 | 见上表 |

### 音量、亮度与窗口

- **音量**：发送 `NX_KEYTYPE_SOUND_UP/DOWN/MUTE` 系统媒体键，由 macOS 自己调音量并显示原生 HUD。
- **亮度**：内置屏优先调用 DisplayServices；不支持时回退到 gamma 软件调光，退出时自动恢复。
- **最大化**：第一次铺满当前屏幕；再次触发还原到放大前尺寸。只有 MouseInc 最大化过的窗口才会还原，系统本来就最大化的窗口不会被误判成缩小。
- **还原**：`Restore` 始终还原到记录尺寸；没有记录时回退到系统 zoom 按钮。
- **最小化**：清空该窗口的放大记录，下一次最大化不会还原到旧尺寸。

### 热键与提示

默认热键：

| 热键 | 动作 |
| --- | --- |
| `Ctrl+Option+D` | 打开设置 |
| `Ctrl+Option+P` | 暂停/恢复手势 |

热键语法兼容原版：`Ctrl` / `Alt` / `Shift` / `Cmd`（`Win` 等同 `Cmd`），例如 `Cmd+R`、`Ctrl+Up`。

常用的 Windows 组合会自动翻译：

| Windows | macOS |
| --- | --- |
| `Ctrl+C/V/X/Z/A/S/F/P/W/T/N/R/Q` | `Cmd+...` |
| `Alt+F4` | `Cmd+W` |
| `Alt+Left/Right` | `Cmd+[/]` |
| `Win+D` | `Fn+F11` |
| `Win+Tab` | `Ctrl+Up` |
| `PrintScreen` | `Cmd+Shift+3` |
| `Alt+PrintScreen` | `Cmd+Shift+4` |

手势结束后，动作名显示在 **Dock 上方正中**；未识别显示红色的「无效操作」。

---

## 配置与协议

### 文件位置

| 内容 | 路径 |
| --- | --- |
| 配置 | `~/Library/Application Support/MouseIncMac/MouseInc.json` |
| 日志 | `~/Library/Logs/MouseIncMac.log` |
| 日志轮转 | `~/Library/Logs/MouseIncMac.log.1` |
| 前端资源 | `MouseInc.app/Contents/Resources/web` |

配置结构与 Windows 版 `MouseInc.json` 同构。迁移时可以直接替换配置文件，然后菜单栏「重新加载配置」。

### WebSocket 协议

设置界面通过一条很小的 JSON 协议与宿主通信：

| 方向 | 消息 |
| --- | --- |
| 页面 → 宿主 | `{"type":"load_settings"}` |
| 页面 → 宿主 | `{"type":"save_settings","config":"<json>"}` |
| 页面 → 宿主 | `{"type":"reset_settings"}` |
| 宿主 → 页面 | `{"type":"load_settings","data":{"cfg":{…},"gestures":{…},"version":"3.0.0-mac","admin":0}}` |

### 本地服务

```text
http://127.0.0.1:46321/mouseinc/index.html
ws://127.0.0.1:46321/ws
```

- 默认端口 `46321`，可用 `MOUSEINC_PORT` 覆盖。
- 端口被占用时自动回退到临时端口。
- 只绑定 loopback，不会暴露到局域网。
- 静态资源做了路径穿越校验。

### 兼容性说明

- 未知字段在保存时会保留，不会因为 macOS 版不认识而丢失。
- 原版 `Gestures[].Data` 可以直接使用，形状手势能继续工作。
- `MatchGlobal` / `MatchCustom` / `ExcludeList` / `Hotkeys` / `HotCorner` / `WheelEdge` / `Keycast` 等字段名保持一致。
- 少数 Windows 专有动作会跳过并写日志，不会导致整个配置保存失败。

---

## 动作参考

动作使用数组表示：`["动作名", "参数", ...]`。动作名不区分大小写。

### 已实现动作

| 动作 | 示例 | 说明 |
| --- | --- | --- |
| `SendKeys` | `["SendKeys", "Cmd+C"]` | 发送按键到当前前台应用 |
| `SendKeyDown` | `["SendKeyDown", "Ctrl"]` | 只按下，慎用 |
| `SendKeyUp` | `["SendKeyUp", "Ctrl"]` | 只弹起，慎用 |
| `Execute` | `["Execute", "open -a Safari"]` | 打开网址、文件或执行 shell 命令 |
| `Activate` | `["Activate", "Safari"]` | 激活或启动应用 |
| `SetClipboard` | `["SetClipboard", "text"]` | 写入剪贴板 |
| `GetClipboard` | `["GetClipboard"]` | 读取剪贴板到临时变量 |
| `MouseMove` | `["MouseMove", "100", "200"]` | 移动鼠标 |
| `SendClick` | `["SendClick", "left"]` | 发送左键点击（目前仅实现左键） |
| `Window` | `["Window", "Maximize"]` | 窗口操作，见下表 |
| `Volume` | `["Volume", "+5"]` | 系统音量，`MUTE` 为静音切换 |
| `Brightness` | `["Brightness", "-5"]` | 屏幕亮度 |
| `MissionControl` | `["MissionControl", ""]` | 打开调度中心 |
| `Screenshot` | `["Screenshot", "ToClipboard"]` | 截图到剪贴板或桌面 |
| `Internal` | `["Internal", "Settings"]` | 内部功能，见下表 |
| `Delay` | `["Delay", "500"]` | 等待毫秒 |
| `Print` | `["Print", "%clipboard%"]` | 写日志，便于调试 |
| `ShowTips` | `["ShowTips", "完成"]` | 显示提示气泡 |
| `tempstr` | `["tempstr", "value"]` | 写入临时字符串 |
| `Algorithm` | `["Algorithm", "md5", "text"]` | `b64encode` / `b64decode` / `urlencode` / `urldecode` / `md5` / `sha1` / `sha256`；结果写入剪贴板和临时变量 |

### 窗口动作

| 参数 | 行为 |
| --- | --- |
| `Maximize` | 首次铺满；再次触发还原到放大前尺寸 |
| `Restore` | 始终还原到记录尺寸；无记录时触发系统 zoom |
| `Minimize` | 最小化 |
| `Close` | 关闭窗口：按鼠标下窗口的 AX 关闭按钮（快且准），取不到 / 被禁用 / 按下失败时才激活该 App 发 `Cmd+W` 兜底。浏览器里想「关标签页」请用**自定义匹配**里的 `SendKeys Cmd+W` |
| `CloseAll` | 关闭该 App 的全部普通窗口 |
| `Center` | 居中 |
| `Top` | 移动到屏幕可见区域顶部（macOS 没有跨进程置顶公共 API） |

### 内部动作

| 参数 | 行为 |
| --- | --- |
| `Exit` | 退出 MouseInc |
| `Pause` | 暂停/恢复手势 |
| `Reload` | 重新加载配置 |
| `Config` | 写入配置项 |
| `Settings` | 打开设置 |
| `Delay` | 等待 |
| `Print` | 写日志 |
| `ShowTips` | 显示提示 |
| `tempstr` | 临时字符串 |

### 未实现动作

以下动作会写日志后跳过：

```text
CloseSimilar
HideTray
ShowTray
ToggleTray
Icon
ClipboardMenu
Exclude
```

### 安全提示

`Execute` 会执行配置里的 shell 命令。只导入你信任的 `MouseInc.json`；不要直接运行来源不明的配置文件。

---

## 技术架构

```mermaid
flowchart LR
    UI["Vue 3 设置界面<br/>Element Plus"] -->|HTTP + WebSocket JSON| Server["LocalServer<br/>127.0.0.1:46321"]
    Server --> Store["ConfigStore<br/>MouseInc.json"]
    Store --> Engine["GestureEngine<br/>CGEventTap"]
    Engine --> Recognizer["GestureRecognizer<br/>方向序列"]
    Engine --> Shape["GestureShape<br/>DTW 形状匹配"]
    Engine --> Runner["ActionRunner<br/>动作字典"]
    Runner --> macOS["macOS APIs<br/>AX / CoreAudio / Media Keys"]
    Engine --> Overlay["Overlay / GestureTip<br/>轨迹与提示"]
```

### 模块职责

| 模块 | 职责 |
| --- | --- |
| `AppDelegate` | 菜单栏、生命周期、权限引导 |
| `LocalServer` | 静态资源、HTTP、手写 RFC6455 WebSocket |
| `ConfigStore` | 配置读写、默认配置、线程安全、旧字段迁移 |
| `SettingsWindowController` | WKWebView 加载原版设置界面 |
| `GestureEngine` | 事件 Tap、手势状态机、热键、边缘滚动、触发角、AltDrag |
| `GestureRecognizer` | RDP 简化、方向序列提取 |
| `GestureShape` | 形状模板归一化与 DTW 匹配 |
| `GestureSign` | `UP-DOWN` / `上右下` / `UR` → `UDLR` |
| `ActionRunner` | 动作字典、窗口、音量、亮度、截图、内部动作 |
| `Overlay` | 全屏透明轨迹层 |
| `GestureTip` | Dock 上方动作提示 |
| `KeycastOverlay` | 按键回显 |
| `SoundFeedback` | 音量反馈音、按键音效 |
| `HUD` | 普通提示气泡 |
| `SelfTest` | 无 GUI 自检 |

### 线程模型

- 事件 Tap 回调在专用 RunLoop 上高频执行，手势状态尽量只做轻量计算。
- `ConfigStore` 使用递归锁保护跨线程读写，避免网络线程保存配置时与事件 Tap 读取冲突。
- 窗口操作通过主线程异步执行 AX API，避免阻塞事件回调。
- `ActionRunner` 使用串行队列按顺序执行动作，动作之间保留 100ms 间隔。

---

## 开发与调试

### 编译

```bash
cd MouseIncMac
swift build --disable-sandbox
```

### 自检

```bash
./.build/debug/MouseIncMac --selftest
```

覆盖：

- 手势符号解析
- 方向序列识别
- 斜向手势起笔方向
- 形状模板命中
- 默认配置完整性
- 边缘触发边界
- 节流档位
- 亮度符号
- 最大化 toggle 判定
- 合成音效 WAV 解码

成功时输出：

```text
SELFTEST PASSED
```

### 协议测试

先启动 App，再运行：

```bash
python3 scripts/ws_test.py 46321
```

会模拟原版前端完成：

- `load_settings`
- `save_settings` 并校验落盘
- `reset_settings`（默认跳过，需 `--reset`）
- 静态资源与 WebSocket 握手

成功时输出：

```text
ALL OK
```

### 使用开发版前端

```bash
MOUSEINC_PORT=46330 \
MOUSEINC_WEB_ROOT=../repo/dist \
./.build/debug/MouseIncMac
```

### 调试参数

| 参数 | 作用 |
| --- | --- |
| `--show` | 启动时打开设置 |
| `--glog` | 输出手势状态机细节 |
| `--selftest` | 运行自检后退出 |
| `--simgesture <秒> <符号>` | 合成右键手势并按住指定秒数 |
| `--simnojitter` | 合成手势时不加抖动 |
| `--voltest` | 调低音量 5% 并显示 HUD |
| `--voldemo` | 演示音量 HUD |
| `--wintest` | 依次测试最大化、最小化、激活 |
| `--tipdemo` | 演示动作提示 |
| `--snapshot <路径>` | 渲染设置页截图 |
| `--route <路由>` | 配合 `--snapshot` 指定页面 |

示例：截取手势列表页。

```bash
open build/MouseInc.app --args \
  --snapshot /tmp/gesture-list.png \
  --route /gesture/list
```

### 前端检查

```bash
cd repo
npm run lint
npm run build
```

---

## 目录结构

```text
.
├── README.md                  # 本文档
├── MouseIncMac/               # macOS Swift 宿主
└── repo/                      # Vue 设置界面（基于 shuax/MouseInc.Settings 修改）
```

`MouseIncMac/` 内部结构：

```text
MouseIncMac/
├── Package.swift
├── Resources/
│   ├── Info.plist
│   └── AppIcon.icns          # 由 scripts/make_icon.sh 生成
├── screenshots/
│   ├── gesture-list.png
│   ├── gesture-settings.png
│   ├── quick-switch.png
│   ├── volume-hud.png
│   └── gesture-tip.png
├── Sources/MouseIncMac/
│   ├── main.swift
│   ├── AppDelegate.swift
│   ├── ConfigStore.swift
│   ├── LocalServer.swift
│   ├── SettingsWindowController.swift
│   ├── GestureEngine.swift
│   ├── GestureRecognizer.swift
│   ├── GestureSign.swift
│   ├── GestureShape.swift
│   ├── GesturePreview.swift
│   ├── GestureTip.swift
│   ├── ActionRunner.swift
│   ├── Overlay.swift
│   ├── KeycastOverlay.swift
│   ├── SoundFeedback.swift
│   ├── HUD.swift
│   ├── VolumeHUD.swift
│   ├── SelfTest.swift
│   └── Log.swift
└── scripts/
    ├── build_app.sh          # 构建 .app（通用二进制）
    ├── make_dmg.sh           # 打包 DMG + PKG
    ├── make_icon.sh          # 生成 AppIcon.icns
    ├── make_icon.swift       # 图标绘制（CoreGraphics）
    └── ws_test.py            # WebSocket 协议回归测试
```

---

## 常见问题

### 手势完全没有反应

1. 确认「系统设置 → 隐私与安全性 → 辅助功能」里 MouseInc 已勾选。
2. 查看日志 `~/Library/Logs/MouseIncMac.log` 是否有 `无法创建事件 Tap`。
3. 重新构建后签名会变化，先取消勾选再重新勾选，然后重启 App。
4. 确认设置里「鼠标手势」开关是打开的。

### 重新编译后授权失效

ad-hoc 签名每次构建都会变，这是预期行为。临时方案是重新勾选辅助功能；长期方案是使用固定证书签名，见「路线图」。

### `/ UP` 为什么有时不还原

`Maximize` 的还原需要同时满足：

- 当前窗口已经铺满（8pt 容差）；
- 这个窗口是 MouseInc 最大化过的；
- 还保留着放大前尺寸。

系统本来就最大化的窗口不会被直接还原，避免出现「想放大却变小」。

### 浏览器里斜向手势被垂直手势抢答

已修复。斜向 `/ UP`、`/ DOWN` 与纯方向 `UP`、`DOWN` 分开匹配；浏览器规则只对纯方向生效。

### 音量 HUD 不出现

音量是通过系统媒体键实现的，HUD 由 macOS 绘制。请确认默认输出设备可用；如果系统本身没有显示 HUD，可以检查「系统设置 → 声音」。

### 外接屏亮度无效

内置屏优先走 DisplayServices；外接屏通常只支持 gamma 软件调光，部分显示器不支持 DDC 亮度控制。

### 窗口动作没有反应

- 确认辅助功能权限正常。
- 某些全屏应用、游戏或非标准窗口会拒绝 AX 窗口操作。
- 「关闭窗口」用 `Window → Close`：它按窗口关闭按钮，Qt / Java / 自绘窗口这类不绑定 `Cmd+W` 的应用也能关。
- 浏览器里希望关的是**标签页**而不是整个窗口：到「自定义匹配」的「浏览器」组里给 `DOWN-RIGHT` 配 `SendKeys Cmd+W`（默认配置已带这一条，老配置启动时会自动补上）。
- `Top` 只是移动到屏幕顶部，不是系统级 always-on-top。

### 设置页白屏或打不开

- 确认 `MouseInc.app/Contents/Resources/web/index.html` 存在。
- 确认端口没有被占用；被占用时会回退到临时端口。
- 查看日志中的 `ready: http://127.0.0.1:...` 地址。

### 按键音效没有声音

- 确认设置里 `KeySound` 已打开。
- 确认系统输出音量不为 0。
- App 自己合成的按键（例如手势触发 `Cmd+C`）不会播放按键音，这是为了避免回声。

---

## 已知限制

- 项目未做 Apple 公证，使用 ad-hoc 签名；分发给他人时对方可能需要在系统设置中手动允许。
- Windows 专有的托盘、CapsLock LED、输入法状态、剪贴板管理器、OCR、贴图等功能未实现。
- 少数应用不支持 AX 窗口操作，窗口动作可能无效。
- `SendKeys` 发送到当前前台应用，不会自动激活手势起点窗口；`Window Close` 的 `Cmd+W` 兜底会先激活鼠标下窗口所属的 App。
- 浏览器里的关闭手势由「自定义匹配」优先接管（`Cmd+W` 关标签页），只有自定义匹配没命中时才回落到全局动作。
- 少数自绘窗口既没有 AX 关闭按钮、也不响应 `Cmd+W`，这类窗口只能手动关闭。
- `Top` 不是系统级置顶。
- 默认只构建当前机器架构；如需通用二进制，需要分别构建 arm64/x86_64 后用 `lipo` 合并。
- 没有自动更新机制。

---

## 路线图

以下方向按需推进，不代表确定排期：

- 固定证书签名与公证，减少重建后重复授权。
- 剪贴板管理器与快捷菜单。
- OCR / 贴图 / PiP 截图。
- 更完善的多显示器亮度控制。
- 更细的手势编辑器和冲突检测。
- 更多可观测性：手势统计、失败原因面板。

---

## 贡献

欢迎提交 Issue 和 Pull Request。

提交问题时建议附上：

- macOS 版本与芯片架构
- MouseInc 版本 / 构建方式
- `~/Library/Logs/MouseIncMac.log` 相关片段
- 复现步骤
- 相关配置片段（请先移除隐私内容）

提交代码前请至少运行：

```bash
swift build --disable-sandbox
./.build/debug/MouseIncMac --selftest
python3 scripts/ws_test.py 46321
```

前端改动请额外运行：

```bash
cd repo
npm run lint
npm run build
```

---

## 许可证与致谢

本项目是对 [shuax/MouseInc](https://github.com/shuax/MouseInc) 的 macOS 宿主重写，设置界面来自 [shuax/MouseInc.Settings](https://github.com/shuax/MouseInc.Settings)。

MouseInc、MouseInc.Settings 及其相关资源的版权归原作者所有。使用、修改和分发请遵循上游仓库的许可证与授权说明。

感谢：

- [shuax](https://github.com/shuax) 与 MouseInc 项目
- Vue、Vite、Element Plus、Vuex、Vue Router、Vue I18n
- 所有提交 Issue、测试和反馈的用户
