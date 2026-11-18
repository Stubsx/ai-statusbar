---
name: lingmou-data
description: 只读查询和解释本机灵眸（Lingmou、灵眸菜单栏、AI StatusBar）汇总的数据，并提供 lingmou-data CLI。只要用户问“我的 AI 用量/Token/模型用量/配额/费用/TPS/首词耗时/工具状态/最近任务”“灵眸数据在哪里”“怎么看 collector-cache.json 或 usage.sqlite”，或想按今天、近 7 天、近 30 天、本机/多设备统计自己的 Codex、Kimi、Claude 等数据，就应优先使用此 skill。它执行真实本地查询并解释口径，不用于修改灵眸源码、删除记录、读取会话正文或导出凭据。
---

# 灵眸本地数据查询

用随灵眸安装的 `lingmou-data` 查询真实数据。优先执行 CLI 并回答结果，不要只给用户一段尚未运行的示例，也不要重新解析各 AI 工具的原始数据库。

## 快速开始

```bash
lingmou-data summary                 # 状态、今日用量、配额总览
lingmou-data status                  # 各工具状态和最近任务
lingmou-data usage --period today    # 今日分工具、分模型 Token
lingmou-data usage --period 7d       # 近 7 日，含今日
lingmou-data usage --period 30d      # 近 30 日，含今日
lingmou-data quota                   # 配额和重置时间
lingmou-data speed                   # 分模型 TPS
lingmou-data cost --period 7d        # 公开 API 单价费用估算
lingmou-data raw                     # 完整原始 JSON 快照
```

每个查询子命令都支持 `--json`。脚本只依赖 Python 3 标准库；灵眸 App 本身不依赖 Python。若命令不在 PATH，使用可移植的完整路径：

```bash
~/.agents/skills/lingmou-data/scripts/lingmou-data summary
```

## 查询规则

1. 默认查本机 `usage`。只有用户明确要求所有设备或合并数据时才加 `--merged`，它对应 `usage_merged`；账号配额不合并，速度明细也始终只来自本机。
2. 默认复用灵眸采集器约 10 秒的新鲜缓存。用户要求“立即刷新”或明确怀疑缓存过期时再加 `--refresh`；不要为每个小问题连续刷新。
3. `today` 是自然日；`7d` 和 `30d` 是含今日的滚动窗口。分别保留输入、输出、缓存 Token，不要把其中一列当成总用量。
4. 回答时说明时间范围与“本机/多设备合并”口径。列出实际数值和采集时间；没有数据就说没有，不猜测账号状态。
5. 用户要工具明细时用 `usage --tool <标识>`；要结构化结果时用 `--json`。速度查询可切换 `--view models|recent|sessions`，后两者支持 `--tool` 和 `--limit`。
6. 找不到采集器时，确认 `/Applications/灵眸.app` 是否已安装。也可用 `--collector <路径>` 或 `LINGMOU_COLLECTOR` 指定采集器；已有快照可用 `--input <JSON 文件>` 离线查询。

## 数据口径与隐私

- CLI 只调用灵眸自带的 `lingmou-collector --json` 或读取用户指定的快照，不直接修改 `~/.ai-statusbar/`，不读取对话正文，不输出登录令牌、钥匙串或密钥。
- 状态与原始 JSON 可能含任务标题和会话 ID；分享截图或输出前先按用户环境判断是否隐藏，不要把本地数据自动上传给第三方。
- 配额由对应厂商接口提供，可能暂时不可用。费用是按公开 API 单价计算的估算，不是订阅或服务商实际账单；未计价模型不计入金额。
- `speed --view models` 汇总最近请求；`sessions` 汇总保留期内会话。生成 TPS 与整轮 TPS 是不同口径，不要混合平均。
- 刷新采集是否联网查询配额遵循用户在灵眸中的设置。这个 skill 自身没有网络上传功能。

详细字段和本地文件位置只在需要排查或解释时阅读 [references/data-layout.md](references/data-layout.md)。本地事件订阅是独立、默认关闭的接口，不要把事件保留列表当作完整审计日志。
