# 任务岛 · Task Island

在 Mac 上同时用几个 AI 工作时，把「还在跑」「等你选择」「本轮结束」放到一处。你可以切去做别的事，等任务岛提醒你回来。

**macOS 14+**　·　Apple 芯片与 Intel　·　简体中文　·　2.3.6 预览版

**[下载 Mac 安装包](https://github.com/chronosiii1124-collab/task-island/releases/download/v2.3.6-macos-preview.1/TaskIsland-2.3.6-macOS.dmg)**　·　[60 秒演示](https://github.com/chronosiii1124-collab/task-island/releases/download/v2.3.6-macos-preview.1/TaskIsland-2.3.6-demo.mp4)　·　[源码 ZIP](https://github.com/chronosiii1124-collab/task-island/releases/download/v2.3.6-macos-preview.1/TaskIsland-2.3.6-macOS-Source.zip)　·　[安装 Skill](Skills/task-island-install/SKILL.md)　·　[隐私说明](PRIVACY.md)

> 预览版使用临时签名，尚未通过 Apple 公证。macOS 可能会拦截安装。开发者可[从源码构建](#从源码构建)。

![三款 AI 正在处理不同任务，鼠标移到悬浮条后展开任务列表。模拟演示。](docs/running.jpg)

## 2.3.6 更新与升级

- 在「添加来源」搜索软件，在任务列表按任务、对话、项目名或软件筛选。可以用空格组合关键词。
- 点击反重力任务时可自动展开侧栏，核对会话后再标记已读。Codex 打开请求尚未得到确认时保留提醒。
- 查看进行中的任务不会提前消耗完成提醒。来源设置读写异常时会提示，可在「添加来源」复制脱敏诊断。

**从公开版 2.3.5 升级**　右键悬浮条退出任务岛，把新版拖到原安装目录，选择「替换」。同一 Mac 用户无需删除偏好或解除 Bark 绑定。重新打开后核对来源、手机开关和辅助功能权限。临时签名变化可能触发钥匙串重新授权，请核实应用来源。开启自动提醒的用户可发送一次锁屏测试，确认手机收到。旧版仍可从[上一版发行页](https://github.com/chronosiii1124-collab/task-island/releases/tag/v2.3.5-macos-preview.1)下载。

## 少切几次窗口

- **看进度**　鼠标停在悬浮条上，按软件看任务名和用时。有真实进度数据时才显示百分比。
- **处理选择**　出现可识别的选择请求时，岛上会短暂显示橙色提示。选择仍在原软件中完成。
- **看结果**　完成卡片停留约 7 秒。错过提醒也可以展开列表，查看未读结果。点任务可尝试返回原对话。
- **清掉已读**　能确认已读的结果自动收起。按软件清理只隐藏提醒，不会删除原始对话。

## 安装与试跑

| 平台 | 当前状态 |
| --- | --- |
| Mac | 预览版。选择 macOS 的 DMG 或配套源码 ZIP |
| Windows | 测试中，暂未开放下载 |

在[发行页](https://github.com/chronosiii1124-collab/task-island/releases/tag/v2.3.6-macos-preview.1)下载 Mac 预览版和 SHA-256 校验值。附件中的 60 秒演示有中文字幕，使用模拟任务和锁屏画面。

遇到系统拦截请停止安装，保留系统保护设置。参阅 [Apple 的安全说明](https://support.apple.com/zh-cn/102445)。

1. 打开 DMG，将「任务岛」拖到「应用程序」，再双击启动。已有公开预览版的用户请按上面的升级步骤操作。
2. 在「添加来源」点 **试跑 30 秒**。无需真实 AI、手机绑定或辅助功能授权。
3. 选择不含敏感文件的测试目录，勾选正在使用的软件。在该目录新建一轮对话，观察任务是否出现。

![添加来源页面，首次启动未选择项目和软件](docs/first-run.png)

右键悬浮条打开设置。隐藏后，点菜单栏的波形图标找回。退出后可按 ⌘ 空格搜索「任务岛」重新启动。

### 从源码构建

需要已登录桌面的 Mac、Apple 命令行开发工具及 macOS SDK。确认源码可信后，在源码根目录运行以下命令。

```bash
bash check.sh
bash build.sh
codesign --verify --deep --strict ".build/任务岛.app"
open -R ".build/任务岛.app"
```

测试采用合成会话和模拟发送端。构建产物位于 `.build`。最后一步在访达中选中应用。签名完整性检查不能替代 Apple 公证。

也可以把已解压的源码目录交给 Codex，提示它「请先阅读 Skills/task-island-install/SKILL.md，再帮我构建和安装任务岛。保留已有设置，不改系统权限。」

![模拟的完成卡片展示软件、任务和用时](docs/complete.jpg)

## iPhone 提醒

可选用第三方应用 [Bark](https://apps.apple.com/cn/app/id1403753865)。iPhone 和 Mac 可以使用不同网络，Mac 需要保持运行、唤醒并联网。

1. 在 iPhone 开启 Bark 的通知、锁定屏幕和声音。打开 Bark，在「复制」右侧的下拉菜单中选「复制Key」。`YOUR_KEY` 是示例占位符。
2. 在 Mac「连接手机」里保存设备码。不要把设备码发给别人，也不要贴到公开反馈中。
3. 锁定 iPhone，回到 Mac 发送锁屏测试。实际收到后再确认并打开自动提醒。用一个真实任务复测。

预览版的手机提醒只展示软件名和状态，例如「Codex · 已完成」。项目名、对话和用时留在本机。[了解读取范围和发送的数据](PRIVACY.md)

## 兼容范围

| 软件 | 可以试什么 |
| --- | --- |
| Codex | 同一目录的并行对话、等待选择、已读同步。可单独开启子目录 |
| Antigravity（反重力） | 识别进行中和本轮结束的会话 |
| DeepSeek Harness | 读取本地任务记录，点击后尝试在侧栏定位原对话 |

暂不包含 Muse。第三方软件更新、记录格式变化或权限不足可能影响识别。定位时请打开来源软件，确保目标会话在侧栏列表中。如果只能恢复窗口，提醒会保留。更多操作见[使用说明](使用说明.txt)。

## 作者与许可

© 2026 LWQ。任务岛以 [GNU GPL 第 3 版](LICENSE)（GPL-3.0-only）发布，按许可提供，不附带担保。第三方软件名称和标识归各自权利人所有。
