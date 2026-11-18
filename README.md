# 灵眸

灵眸是一个 macOS 菜单栏工具，用来汇总本机 AI 编程工具的运行状态、最近任务、Token 用量和配额。目前支持 Codex App/CLI、Kimi Code、Kimi Work、Claude Code、Hermes、ZCode、DSH（DeepSeek Harness）和 Antigravity。

> 灵眸不是上述产品的官方组件，也不隶属于 OpenAI、Moonshot AI、Anthropic 或其他工具厂商。各产品名称和商标归其权利人所有。

## 功能

- 在菜单栏和可选桌面卡片中显示工作中、空闲、未运行状态。
- 看板收起后的浮球支持晴蓝、水墨两种风格，在「设置 → 通用 → 浮球风格」切换；两种风格均由 Swift 程序绘制整齐圆润的静态色面，不依赖图片素材。晴蓝保持清透明亮，水墨保持克制单色，均保留眨眼、视线跟随和状态数字。球体内部只有一段柔光沿内缘缓慢绕行，不再生成水纹噪声或整球流动帧；空闲 18 秒、工作 7 秒一循环，工作时另有一条简洁轨道弧表达状态。流光和轨道由原生图层播放，隐藏时暂停，休眠时流光静止，开启系统「减少动态效果」时使用静态画面。
- 「设置 → 通用 → 低能耗模式」可关闭浮球流光和工作轨道旋转，保留眼睛跟随、眨眼与状态提示；晴蓝、水墨均适用，切换立即生效并记住本机选择。
- 显示近期任务标题、当日 Token 用量和近十周活跃热力图。
- 状态页和原生菜单按会话展示保留期内已完成请求的平均 TPS 与平均首词耗时，行内以「平均」标注，悬停直接切换到「最新」结果，移出恢复平均；系统提示同时列出两组数值。TPS 用总输出 Token 除以总耗时，生成计时与整轮计时分别计算，不跨会话或工具混合。ZCode 支持首 token 后的生成速度与整轮平均速度；Kimi Code / Kimi Work 使用 `llmStreamDurationMs` 计算生成速度，旧日志缺少该字段时回退为整轮平均；Codex 使用 `task_complete.time_to_first_token_ms` 计算扣除首轮等待的有效速度，已有完成事件一次性安全回填且不重复计入每日用量；没有有效 TTFT 时不显示速度，不再用整轮平均代替。请求明细默认保留 90 天，可在「设置 → 数据」改为 30 天、365 天或永久，也可单独清空；每日用量仍长期保留。
- 可选用量同步：多台设备共用一个目录（默认 iCloud Drive）汇总用量与活跃，默认展示全部设备、可切回本机；请求级速度明细不参与同步。
- 默认联网查询已登录工具的配额（可在设置中关闭）；接口不可用时自动降级。
- Kimi Code 显示 7天/5小时配额；检测到 Kimi Work 时自动显示其本月会员额度；Antigravity 运行时通过本机服务显示 Gemini、Claude/GPT 的 5 小时配额与重置时间，支持的服务端摘要也包含每周窗口。
- 按 Harness 只展示运行中的会话和未查看的新结果，同一对话只显示一次；会话直接平铺，运行与待查看数量和小图标一致。点击会话跳转后同步移除已读结果与提醒；本机历史保留 7 天 / 200 条，不混入状态列表。
- 点击会话直达支持的对话，或打开原应用与宿主，同时清除这条会话已显示的未读提醒；连接诊断解释未运行、未发现、数据失败与配额过期。
- 可选合并提醒、暂时静音、演示模式隐藏标题、低配额及恢复提醒。
- 状态、用量、活跃、配额四页统一为 380 点宽，任务增加时在面板内滚动。顶栏平铺「状态、用量、活跃、配额」四个小按钮，一次露出约三个半，溢出边缘以磨砂玻璃渐隐，支持 macOS 左右滚动和单击切换；⌘1–⌘4 直接选页。支持登录时启动和手动检查正式版本。
- 桌宠 ZIP 导出、作者与授权元数据、素材校验、创作模板及本地作品目录。
- 可选本地事件订阅，可接入快捷指令、Raycast 与脚本；默认关闭，不自动执行动作。
- 启动时自动安装或按版本更新 `~/.agents/skills/lingmou-data` 查询技能，并提供只读 `lingmou-data` CLI，可查看状态、Token、模型、配额、费用估算和速度；已有同名其他命令不会被覆盖。
- 可选 Dock 图标和背景自适应外观。
- 缺少某个工具或本地数据格式不兼容时，不影响其他工具运行。

体验路线图与验收记录见 [产品计划](docs/PRODUCT_ROADMAP.md)。详细说明：[工具支持矩阵](docs/TOOLS.md) · [适配贡献](docs/ADAPTERS.md) · [桌宠分享](docs/PETS.md) · [本地事件接口](docs/LOCAL_EVENTS.md)。

## 系统要求

- macOS 12 或更高版本；背景自适应截图需要 macOS 14 或更高版本。
- 安装版不需要 Python 或其他额外运行时。
- 从源码构建需要支持目标系统的 Xcode Command Line Tools；使用 macOS 26 液态玻璃源码构建时需要包含相关 SDK 的新版 Xcode。仓库脚本会自动检查 `DEVELOPER_DIR`、`xcode-select`、系统应用目录，以及已挂载外置磁盘中的 `Applications/应用程序/Xcode*.app`。

先确认环境：

```bash
xcode-select -p
./scripts/with-xcode.sh swift --version
```

如果完整 Xcode 装在外置磁盘，而 `xcode-select -p` 仍显示 `/Library/Developer/CommandLineTools`，无需修改系统全局设置；保持磁盘已挂载，使用仓库脚本即可。也可以显式覆盖：

```bash
DEVELOPER_DIR="/path/to/Xcode.app/Contents/Developer" ./scripts/with-xcode.sh swift test
```

## 从源码安装

```bash
git clone https://github.com/Stubsx/ai-statusbar.git
cd ai-statusbar
./AIStatusBar/build.sh
cp -R AIStatusBar/灵眸.app /Applications/灵眸.app
open /Applications/灵眸.app
```

可选的 Übersicht 小组件位于 `uebersicht-widgets/ai-status.widget/`，它读取 `/Applications/灵眸.app` 中同一份采集器，因此需要先把原生 App 安装到“应用程序”目录。

可选的 SwiftBar 启动器位于 `swiftbar-plugins/ai-cli-status.10s.sh`。它优先使用同目录的 `lingmou-collector`，否则读取已安装“灵眸”中的同一份 Swift 采集器。

开发者可运行 `./scripts/install-local.sh` 构建并替换本机 `/Applications/灵眸.app`。该脚本会关闭同 Bundle ID 的现有实例，不建议用作普通用户安装器。

如果下载的是未经 Apple 公证的构建，macOS 可能阻止首次打开。请只使用你信任的源码或发布包；正式发布应优先使用 Developer ID 签名和 Apple 公证。

## 权限说明

- **通知**：仅在用户启用任务更新或配额提醒后申请。任务标题可能出现在通知中心或锁屏上。
- **屏幕录制**：仅在用户选择“背景自适应”外观时申请，用于截取桌面卡片下方的低分辨率区域并计算明暗；截图不保存、不上传。授权跟随 App 的签名证书：更换签名（如本地构建、不同机器签出的安装包混装）后，系统会视作新 App 重新请求一次；每个签名身份只会自动弹一次授权框，之后可随时在设置里重新触发引导。
- **用量同步**：默认关闭。开启后仅把“日期、工具名、Token 计数”写入用户自选的同步目录（默认 iCloud Drive），供自己的其他设备读取合并；不包含任务标题、会话内容或账号信息。目录内容随所用网盘服务同步，请勿与他人共用同一目录。
- **本地文件**：读取各工具保存的会话元数据、日志、数据库和登录状态，以判断任务状态和计算用量。

详细的数据范围、联网地址和本地缓存见 [PRIVACY.md](PRIVACY.md)。

## 开发与验证

产品迭代的优先级、实施范围和验收标准见 [产品体验迭代计划](docs/PRODUCT_ROADMAP.md)。

```bash
./scripts/with-xcode.sh swift test
./scripts/with-xcode.sh swift run lingmou-collector --json
./scripts/check-open-source.sh
bash scripts/test-experience-visuals.sh
./AIStatusBar/build.sh
./scripts/build-dmg.sh
```

状态采集器和原生界面均使用 Swift 与 macOS 系统框架，没有第三方运行时包依赖。`LingmouCollectorCore` 提供共享采集逻辑，`lingmou-collector` 提供 JSON 和 SwiftBar 命令行输出。提交代码前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请按 [SECURITY.md](SECURITY.md) 报告。

原生 App 的会话跟踪回归可单独运行 `bash scripts/test-busy-sessions.sh`，也已纳入 `check-open-source.sh`。任务连续离开完整的忙碌列表三轮后才推送提醒；列表截断时暂停判定，工具离线或采集失败后重新建立跟踪基线。

本地构建默认用自签名身份 `Lingmou Local` 签名，系统授权（录屏/通知）跟随该证书跨构建保留。多台机器协作时请共用同一张证书：在主力构建机导出 `.p12`，其他机器执行 `./scripts/import-signing-identity.sh lingmou-local.p12` 导入，避免各机器各签各的导致授权反复失效。

本机已安装有效的 Apple 开发者证书时，可把 `security find-identity -v -p codesigning` 列出的完整 `Developer ID Application: ...` 名称写入 `~/.ai-statusbar/signing-identity`（单行纯文本）。本地安装、App 构建和 DMG 发布共用该配置；显式 `SIGN_IDENTITY` 环境变量优先。个人证书名称只保存在本机，不写入仓库。Developer ID 构建启用 Hardened Runtime 和安全时间戳，证书不可用时直接报错；Apple 公证仍需另设 `NOTARY_PROFILE`。

## 版本与发布

App 的公开版本号来自最近的 `vX.Y.Z` tag，普通 commit 只更新内部构建号，不会改变用户看到的版本。每次发布必须先提交 `docs/releases/<tag>.md`，说明相对上一个正式版本的新增、优化和修复，不重复完整功能列表。规范见 [版本发布规范](docs/RELEASING.md)。维护者在 `main` 已推送且 CI 通过后执行：

```bash
./scripts/release.sh v1.3.2
```

脚本会校验版本说明，构建 DMG、推送 annotated tag，并创建附带更新正文和 SHA-256 校验文件的 GitHub Release。签名身份优先读取 `SIGN_IDENTITY`，其次读取本机 `~/.ai-statusbar/signing-identity`，均未配置时使用 `Lingmou Local`；需要 Apple 公证时另设 `NOTARY_PROFILE`。

## 卸载

退出灵眸后删除 `/Applications/灵眸.app`。如需同时删除设置和统计缓存，再删除 `~/.ai-statusbar/`。系统设置中的通知和屏幕录制授权可在“隐私与安全性”中撤销。

## 已知限制

- 各工具的本地数据库和非公开配额接口可能随版本变化，某项数据暂时缺失不代表账号异常。
- 任务标题来自本机工具，可能包含敏感项目名称；可以开启演示模式隐藏标题，或在系统中关闭通知预览。

## 许可证

本项目采用 [MIT License](LICENSE)。
源码仓库和 App 发布包均附带完整许可文本。

维护者准备公开或发布新版本时，请逐项检查 [OPEN_SOURCE_CHECKLIST.md](OPEN_SOURCE_CHECKLIST.md)。
