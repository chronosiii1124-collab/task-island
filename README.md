# 任务岛 · Task Island

在桌面悬浮条里查看 AI 任务进度、待确认事项和完成提醒，点击任务尝试回到原对话。用量中心支持 Codex 和 Orca 的本地 Token 统计。

鼠标悬停展开列表，单击固定，再次单击收起。任务完成时，绿色对勾会跟着提醒出现。需要你确认的任务会保留橙色提示。打开系统的减弱动态效果选项后，面板直接切换。

<p align="center">
  <img src="docs/island-expanded.png" width="408" alt="macOS 展开任务列表，显示进行中、已完成和待处理的模拟任务">
  <img src="docs/island-completed.png" width="360" alt="macOS 完成提醒，显示模拟任务名称和耗时">
</p>

*图为 macOS 预览版的模拟任务。*

## 下载双平台预览版

| 系统 | 安装包 | 使用方法 |
| --- | --- | --- |
| macOS 14 及以上 · Apple 芯片和 Intel | [Mac 2.6.1 · 构建 53](https://github.com/chronosiii1124-collab/task-island/releases/download/dual-preview-mac2.6.1-win2.8.0-1/TaskIsland-2.6.1-macOS-universal-b53.zip) | 解压，将任务岛.app 放入应用程序目录 |
| Windows x64 | [Windows 2.8.0 · 构建 56](https://github.com/chronosiii1124-collab/task-island/releases/download/dual-preview-mac2.6.1-win2.8.0-1/TaskIsland-2.8.0-Windows-x64-b56.zip) | 完整解压到新目录，保留 5 个 DLL，双击 TaskIsland.exe |
| AI Agent | [跨平台安装 Skill](https://github.com/chronosiii1124-collab/task-island/releases/download/dual-preview-mac2.6.1-win2.8.0-1/task-island-install.zip) | 解压后按 SKILL.md 自动选择一个平台 |

[发布说明](https://github.com/chronosiii1124-collab/task-island/releases/tag/dual-preview-mac2.6.1-win2.8.0-1) · [SHA-256 校验值](https://github.com/chronosiii1124-collab/task-island/releases/download/dual-preview-mac2.6.1-win2.8.0-1/SHA256SUMS.txt) · [隐私与权限](PRIVACY.md) · [历史版本](https://github.com/chronosiii1124-collab/task-island/releases)

升级前请正常退出旧版，保留原应用或解压目录。已配置的来源和设置会沿用。

Mac 使用临时签名，未经 Apple 公证。Windows 程序没有代码签名，尚未完成 Windows 真机验收。系统可能拦截打开。请保留系统安全保护。Windows ARM、32 位 Windows 和 Linux 暂无安装包。

## 本次更新

- Mac 展开列表按「项目名 · 工作区名」显示 Orca 对话。未匹配到工作区时显示「未命名对话」，避免将聊天首句当成标题。
- Windows 重新设计首次启动向导和五页设置。任务管理优先显示待确认项，连接手机先选通道再配置，用量中心默认显示近七天趋势和项目排行。

## 让 Agent 安装

把下面这段话发给运行在目标电脑上的 Agent。

> 请从 https://github.com/chronosiii1124-collab/task-island 安装任务岛。先阅读 Skills/task-island-install/SKILL.md，识别本机操作系统和原生架构，仅下载匹配的预览版并验证 SHA-256。保留已有安装和设置，不绕过系统安全检查。报告实际安装路径和启动结果。

[安装步骤与脚本](Skills/task-island-install/SKILL.md) · [版本和摘要清单](Skills/task-island-install/release.json)

## 初次使用

1. Windows 新装会推荐近 30 天的本机项目和相关软件。确认后自动启动 60 秒来源自检与 30 秒本地体验，无需 API Key。也可跳过或手选目录。升级保留旧配置。Mac 可从设置试跑 30 秒。
2. 在添加来源中选择 AI 软件和测试项目。已有同名应用时先退出旧版，保留原目录备份。
3. 右键进入用量中心。统计基于当前电脑可读的索引和日志，可能与服务端账单不同。公开版使用通用、分区 A、分区 B 示例，按目录关键词自动分类。分类不提供访问控制。
4. 手机推送和局域网看板可选。手机锁屏测试需用户同意后单独进行。

## 独立构建

两个平台使用独立源码和版本号。GitHub 自动生成的 Source code 压缩包包含整套源码。

- [macOS](macOS/) 使用 macOS 14+ 和 Swift 编译工具。在 macOS 目录运行 `bash build.sh`，产物在 `.build/任务岛.app`。
- [Windows](Windows/) 使用 .NET 10 SDK 和 Python 3.10+。在 Windows 目录双击 Build.cmd。参阅[使用说明](Windows/使用说明.txt)和[验收清单](Windows/验收.md)。

采用 [GPL-3.0](LICENSE)。第三方依赖的许可见对应目录及运行包。
