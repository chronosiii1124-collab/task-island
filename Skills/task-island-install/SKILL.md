---
name: task-island-install
description: 在 macOS 上从用户提供的任务岛预览版源码构建并安装任务岛，核对应用身份和签名完整性，协助首次试跑、重新打开或排查安装失败。适用于安装任务岛和验证本地构建。
---

# 安装任务岛

先确认用户要构建、安装还是重新打开。仅重新打开时，先查找应用程序目录中的任务岛，核对身份并打开现有版本，不重复安装。

## 确认来源与环境

- 优先使用用户指定的可信源码目录。若此文件与源码同在，源码根目录位于本文件所在目录的上两级。单独安装的 Skill 不一定附带源码。缺少源码时，向用户索取可信目录或链接，不猜仓库地址。
- 通过 `sw_vers -productVersion` 和 `uname -m` 核对 macOS 14 及以上和 arm64 或 x86_64。用 `xcrun --find swiftc`、`xcrun --show-sdk-path`、`command -v codesign`、`command -v lipo` 检查工具。缺少工具时说明需安装 Apple 命令行工具。
- 确认根目录包含 `Sources/main.swift`、`Resources/Info.plist`、`Shared/detection.json`、`build.sh`、`check.sh`。审阅构建和测试脚本。使用干净的源码副本，避免复用来源不明的 .build 或符号链接。

## 构建并核验

在源码根目录依次执行。任意一步失败都先排查原因，不能继续安装旧产物。

```bash
bash check.sh
bash build.sh
codesign --verify --deep --strict ".build/任务岛.app"
plutil -extract CFBundleIdentifier raw ".build/任务岛.app/Contents/Info.plist"
plutil -extract CFBundleShortVersionString raw ".build/任务岛.app/Contents/Info.plist"
lipo -archs ".build/任务岛.app/Contents/MacOS/TaskIsland"
```

测试需要已登录的桌面会话。核对标识为 `local.taskisland.mac.pilot`，版本符合用户选择，架构包括 arm64 和 x86_64。临时签名校验仅说明完整性。系统拦截时保留安全设置，不清除隔离属性。

## 从公开预览版 2.3.5 至 2.3.7 升级到 2.4.0

用户要求升级时，核对旧版与新版应用标识都为 `local.taskisland.mac.pilot`，新版为 2.4.0 构建 42。遇到同名不同标识的应用，保留原件。正常退出旧版，在原目录替换应用，保留可恢复的旧版副本。不要清除偏好或移除钥匙串绑定。替换后复核签名、版本、来源与手机开关。临时签名变化可能需要用户在本机重新授权。不要读取设备码。真实推送需先征得同意。

## 安装和首次体验

1. 只要求构建时，报告产物位置。要求安装时，先检查系统和用户应用程序目录的同名应用、符号链接及正在运行的版本。遇到冲突先说明，保留原有程序、设置和绑定。
2. 新装默认选用户的应用程序目录。确认目标目录没有重定向，且目标不存在，再执行以下命令。复制后对目标重复完整性及标识检查。
   
   ```bash
   dest="$HOME/Applications/任务岛.app"
   test ! -L "$HOME/Applications" && mkdir -p "$HOME/Applications" &&
     test ! -e "$dest" && test ! -L "$dest" && ditto ".build/任务岛.app" "$dest"
   ```
3. 按用户意愿从安装目录打开。引导使用「添加来源 → 试跑 30 秒」。新装不强制选择文件夹，按用户意愿开启软件即可跟进全部本地项目。升级保留原目录。用户如需跨目录跟进，引导在「添加来源」选择「全部项目」。提醒用户切换会清除单独目录限制并暂停跟进，确认后重新打开需要的开关。说明关闭设置、隐藏悬浮条和退出应用的区别。退出后可从应用程序目录再次打开。
4. 默认不启动真实 AI 对话、不改系统权限、不启用手机。用户选择手机提醒时，引导到「连接手机」在本机输入 Bark 设备码，可按 ⌘V 粘贴、⌘A 全选。不要收集、读取或显示设备码。发送真实测试前核实用户意愿，实际锁屏收件以手机端确认为准。

报告安装位置、版本、校验结果和未验证项。
