---
name: task-island-install
description: 在目标电脑上识别 macOS 或 Windows 原生架构，下载、校验并安装对应的任务岛预览版，保留已有设置。
---

# 安装任务岛

仅在用户指定的安装目标电脑执行。若当前机器只是代下载端，先确认实际目标系统。可信仓库为 https://github.com/chronosiii1124-collab/task-island 。下列路径相对于本文件所在目录。先核对 release.json、脚本、目标版本和用户授权。

1. 有 Python 3.9+ 时，在 Mac 运行 `python3 scripts/install.py check`，Windows 运行 `py -3 scripts/install.py check` 或使用 python。只检查时到此停止。已有安装时先确认版本和是否正在运行，保留原目录和配置。只需打开时复用已安装版本。
2. 用户要求安装时把 check 换为 install。仅核对下载包时用 verify。脚本只下载清单中的对应 ZIP，校验 SHA-256 和应用格式。macOS 14+ 的 arm64 和 x86_64 共用通用包，Windows 只接受原生 AMD64。Windows ARM64、Linux、WSL 和未知架构停止，勿猜测或代装另一平台。
3. 无 Python 时，Mac 用 sw_vers -productVersion 和 uname -m，Windows PowerShell 用 [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture。在清单中选择唯一匹配项。用浏览器从指定仓库的 releases/download/{tag}/{file} 下载。分别用 shasum -a 256 或 Get-FileHash -Algorithm SHA256 核对。摘要不一致时停止。通过系统解压工具完整解压，保留来源标记。Mac 安装至 ~/Applications，Windows 置于 %LOCALAPPDATA% 下 Programs/TaskIsland/版本号，保留同目录 DLL。不要覆盖已有文件。
4. Mac 使用临时签名，未公证。Windows 无代码签名。不得移除隔离标记、关闭系统防护、绕过 Gatekeeper 或 SmartScreen。系统阻止时如实说明。摘要通过只证明文件完整。用户要求启动时，使用 Finder 或资源管理器正常打开，检查托盘或悬浮条。Windows 可运行 Check.cmd，退出码 0 表示启动自检通过。
5. 分开报告系统架构、下载版本、校验结果、安装路径和实际启动情况。不要自动启用 AI 来源、辅助功能、局域网看板或手机推送，不读取凭据。

## Windows 2.7.0 首次启动

首次启动由任务岛推荐近 30 天的项目及其软件。让用户确认范围，不代选或开启额外权限。无记录时可手选目录。确认后自动开始 60 秒来源自检及 30 秒本地提醒体验，无需 API Key。体验完成不代表真实来源已经识别成功。升级保留原配置，已有项目或来源时不自动重复向导。旧版仍在运行时请先正常退出，不强制终止。
