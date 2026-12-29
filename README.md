<p align="center"><img src="docs/icon.png" width="84" alt="任务岛应用图标"></p>
<h1 align="center">任务岛 · Task Island</h1>
<p align="center"><strong>让 AI 去工作，不必一直盯着它。</strong></p>
<p align="center">在 Mac 和 Windows 桌面上，一眼看清哪个 AI 还在跑、哪个在等你、哪个已经完成。</p>

<p align="center">
  <a href="#下载预览版">下载预览版</a> ·
  <a href="#用量中心">查看用量</a> ·
  <a href="#手机提醒与看板">连接手机</a> ·
  <a href="#快速上手">快速上手</a> ·
  <a href="#常见问题">常见问题</a>
</p>

<p align="center">
  <img src="docs/island-demo.gif" width="720" alt="悬浮条展开三个并行任务，Orca 等待确认，Codex 完成后弹出绿色对勾，再展开列表查看结果">
  <br>
  <sub>12 秒动效示意 · 模拟任务　｜　<a href="https://github.com/chronosiii1124-collab/task-island/releases/download/v2.4.0-macos-preview.1/TaskIsland-2.4.0-demo.mp4">下载旧版 Mac 60 秒演示</a> · <a href="https://github.com/chronosiii1124-collab/task-island/releases/download/v2.4.0-macos-preview.1/TaskIsland-2.4.0-demo.srt">中文字幕</a></sub>
</p>

## 下载预览版

| 系统 | 安装包 | 使用方法 |
| --- | --- | --- |
| macOS 14 及以上 · Apple 芯片和 Intel | [Mac 2.6.4 · 构建 56](https://github.com/chronosiii1124-collab/task-island/releases/download/v2.6.4-macos-preview.1/TaskIsland-2.6.4-macOS-universal-b56.zip) | 解压，将任务岛.app 放入应用程序目录 |
| Windows x64 | [Windows 2.8.0 · 构建 56](https://github.com/chronosiii1124-collab/task-island/releases/download/dual-preview-mac2.6.1-win2.8.0-1/TaskIsland-2.8.0-Windows-x64-b56.zip) | 完整解压到新目录，保留 5 个 DLL，双击 TaskIsland.exe |
| AI Agent | [跨平台安装 Skill](https://github.com/chronosiii1124-collab/task-island/releases/download/v2.6.4-macos-preview.1/task-island-install.zip) | 解压后按 SKILL.md 自动选择一个平台 |

[Mac 发布说明](https://github.com/chronosiii1124-collab/task-island/releases/tag/v2.6.4-macos-preview.1) · [Mac 与安装 Skill 的 SHA-256](https://github.com/chronosiii1124-collab/task-island/releases/download/v2.6.4-macos-preview.1/SHA256SUMS.txt) · [Windows 发布说明](https://github.com/chronosiii1124-collab/task-island/releases/tag/dual-preview-mac2.6.1-win2.8.0-1) · [Windows 的 SHA-256](https://github.com/chronosiii1124-collab/task-island/releases/download/dual-preview-mac2.6.1-win2.8.0-1/SHA256SUMS.txt) · [隐私与权限](PRIVACY.md) · [历史版本](https://github.com/chronosiii1124-collab/task-island/releases)

升级前请正常退出旧版，保留原应用或解压目录。已配置的来源和设置会沿用。

Mac 使用临时签名，未经 Apple 公证，本次预览包未通过 Gatekeeper 分发评估。Windows 程序没有代码签名，尚未完成 Windows 真机验收。系统可能拦截打开。请保留系统安全保护。Windows ARM、32 位 Windows 和 Linux 暂无安装包。

## 少切几次窗口

你让 Codex 整理用户反馈，让反重力检查移动端页面，又在 Orca 里改首页。十分钟后，最值得你点开的，可能是早就停下来等你选方案的那一条。

把鼠标移到悬浮条上，按软件查看任务。单击固定列表，再点一次收起。

| 看到的状态 | 接下来可以做什么 |
| --- | --- |
| **进行中** | 看看已经跑了多久。有真实进度数据时才显示百分比。 |
| **等你确认** | 点击橙色提醒，尝试回到原对话，在原软件中做选择。 |
| **本轮结束** | 绿色对勾提示任务完成。错过卡片也可以展开列表查看未读结果。 |
| **待确认或检测异常** | 如果会话暂时不可读，先去原软件核实状态，再检查来源设置。 |

<p align="center">
  <img src="docs/island-expanded.png" width="390" alt="Mac 任务列表按软件分组，显示运行时间和未读结果">
  <img src="docs/island-completed.png" width="345" alt="Mac 完成提醒卡片">
</p>

**Mac 上的 Orca 对话**优先显示可用的聊天标题，例如「官网改版 · 首页导航」。在 Orca 里改名后，列表和提醒卡片会跟着更新。没有可用标题时，任务岛用工作区名或对话短号区分任务。多个同名任务可以看短号。

## 用量中心

**这个星期，哪个项目用掉的 Token 最多？** 右键悬浮条打开「用量中心」，先看趋势和项目排行，再查具体任务。下图中「官网改版」排在第一，可以从这个项目开始查。

<p align="center"><img src="docs/windows-usage.png" width="660" alt="Windows 用量中心示例，七天共 328,460 Token，官网改版、任务岛和产品调研分列前三"></p>

- **按项目看**　对比 Codex 和 Orca 的本地用量，查看输入、缓存、输出和推理等明细。
- **看剩余额度**　本地记录提供额度信息时，可查看周额度、短时额度和低余额提醒。Token 总量不能直接换算成订阅额度或费用。
- **控制统计范围**　在采集设置里选项目或切换分区。分区按目录关键词分类，不提供访问控制。本地记录可能缺失，准确账单请以服务商为准。

## 手机提醒与看板

离开电脑一会儿，想知道什么时候该回来？只想收结果，可以选一种推送。想随时看任务列表，可以用局域网看板。

| 连接方式 | 适合的场景 |
| --- | --- |
| Bark | 在 iPhone 上收提醒。Mac 端可分别设置完成、待处理和失败铃声。 |
| ntfy | 在手机上订阅通知。请保管好订阅名。 |
| WxPusher | 用微信接收任务提醒。 |
| 局域网看板 | 在同一可信网络里，用手机浏览器查看只读任务列表。 |

<p align="center">
  <img src="docs/windows-phone.png" width="440" alt="Windows 连接手机页，提供四种连接方式">
  <img src="docs/iphone-sounds.png" width="295" alt="Mac 端为三种任务状态分别设置 iPhone 铃声">
</p>

Mac 上的 Bark 提醒选「软件和项目」时，无法确认 Orca 项目就只显示软件和状态。要隐藏名称，请选「仅编号」。

在「连接手机」选择通道，按提示完成绑定。需要推送时，先在自己手机上测试，再打开自动提醒。**试听也会发送通知。** 局域网看板使用未加密的 HTTP，持有链接的人可能看到任务信息，用完请关闭。

## 快速上手

**先花 30 秒看一次模拟任务。** 打开「添加来源」，点击「试跑 30 秒」，关掉设置窗口看悬浮条。无需 API Key，也不用绑定手机。

| macOS | Windows |
| --- | --- |
| <img src="docs/first-run.png" width="385" alt="Mac 添加来源页面示例"> | <img src="docs/windows-welcome.png" width="320" alt="Windows 首次启动，选择项目、软件和统计范围"> |
| 右键悬浮条进入设置，选择全部项目或指定目录，打开要跟进的软件。 | 首次启动会推荐近 30 天的本机项目。核对目录和软件后再确认，也可以稍后手选。 |

接下来，在所选目录发起一个真实任务。打开对应软件的「自检」或「重测」，观察 60 秒内能否看到任务开始、等待和结束。图片均为模拟数据，旧版 Mac 示例中的选项可能与当前版本略有差异。

<details>
<summary><strong>浏览 Windows 新版设置</strong> · 添加来源、任务管理、通用</summary>

| 添加来源 | 任务管理 |
| --- | --- |
| ![按软件开启跟踪和自检](docs/windows-sources.png) | ![待确认事项置顶，右上角可新建手动任务](docs/windows-tasks.png) |

这两页都支持 Ctrl+F。窗口较窄时，鼠标悬停在导航图标上可看到名称。只想关闭完成卡片，可以在「通用」里单独关闭，保留等待确认提醒。

<p align="center"><img src="docs/windows-general.png" width="620" alt="通用设置中分别控制悬浮条、任务声音、完成卡片及额度显示"></p>

另外两页见上方的[连接手机](#手机提醒与看板)和[用量中心](#用量中心)。

</details>

## 让 Agent 安装

把下面这段话发给运行在目标电脑上的 Agent。

> 请从 https://github.com/chronosiii1124-collab/task-island 安装任务岛。先阅读 Skills/task-island-install/SKILL.md，识别本机操作系统和原生架构，仅下载匹配的预览版并验证 SHA-256。保留已有安装和设置，不绕过系统安全检查。报告实际安装路径和启动结果。

[安装步骤与脚本](Skills/task-island-install/SKILL.md) · [版本和摘要清单](Skills/task-island-install/release.json)

## 支持哪些 AI 软件

| 软件 | Mac / Windows 任务识别 | 本地 Token 统计 | 使用提示 |
| --- | --- | :---: | --- |
| Codex | 本机会话 | ✓ | 可并行跟进多条对话。等待选择取决于可读的事件记录。 |
| Orca | 本地 Codex 对话，Mac 也可跟进内嵌反重力 | Codex | Mac 按本机会话编号定位。切换项目后请核对跟踪范围。 |
| Antigravity（反重力） | 本地会话记录 | — | 可跟进运行和结束状态。 |
| DeepSeek Harness | 本地任务记录 | — | 定位原对话时请先打开侧栏。 |
| Muse | 窗口识别 | — | 需要可访问的窗口控件，无法可靠区分窗口里的不同项目。 |

## 常见问题

<details>
<summary><strong>AI 正在工作，为什么列表里看不到？</strong></summary>

1. 核对「添加来源」中的软件开关、项目目录和子目录范围。Windows 切换目录后需重新勾选软件。
2. 在原软件发起一轮新任务，再点「自检」。只识别到结束时，换一个持续时间稍长的任务复测。
3. Muse 等窗口识别需要可访问的界面。Mac 可检查辅助功能权限。Codex 本地会话读取不依赖该权限。
4. 仍然异常时，记录系统、应用版本和复现步骤。能看到「复制故障信息」时，可先检查摘要再[提交反馈](https://github.com/chronosiii1124-collab/task-island/issues)。请勿提交原始会话文件、设备码或未遮挡的截图。

</details>

<details>
<summary><strong>点任务只打开了窗口，怎么回到原对话？</strong></summary>

先启动来源软件，展开会话侧栏，再点击任务。软件版本、会话记录和窗口权限都会影响定位。无法确认跳转成功时，结果可能保留未读。「清理」只收起该软件已结束的提醒，不删除原始对话。

</details>

<details>
<summary><strong>锁屏收不到提醒，或者同一条收到两次？</strong></summary>

先用真实任务验证来源识别。检查手机通知权限、专注模式和任务岛的自动提醒开关。多个通道同时开启可能重复通知。Windows 的本地试跑与手动任务只在电脑上提示。

</details>

## 隐私与权限

任务岛在本机解析记录，**不向作者上传会话或用量**。原始记录可能含有对话正文。Mac 默认开启本机用量监控，Windows 新装确认前不开启。启用第三方推送后，服务商会收到相应的接收凭据与提醒内容。共享屏幕前请留意任务标题和通知。

[查看数据范围、存储位置和第三方服务说明](PRIVACY.md)

## 独立构建

两个平台使用独立源码和版本号。GitHub 自动生成的 Source code 压缩包包含整套源码。

- [macOS](macOS/) 使用 macOS 14+ 和 Swift 编译工具。在 macOS 目录运行 `bash build.sh`，产物在 `.build/任务岛.app`。
- [Windows](Windows/) 使用 .NET 10 SDK 和 Python 3.10+。在 Windows 目录双击 Build.cmd。参阅[使用说明](Windows/使用说明.txt)和[验收清单](Windows/验收.md)。

采用 [GPL-3.0](LICENSE)。第三方依赖的许可见对应目录及运行包。
