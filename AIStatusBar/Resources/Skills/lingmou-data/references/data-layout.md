# 灵眸数据布局与字段

优先用 `lingmou-data`，不要直接写这些文件。路径中的 `~` 始终表示当前用户家目录。

## 查询入口

采集器位于：

```text
/Applications/灵眸.app/Contents/Resources/lingmou-collector
```

常用原始命令：

```bash
"/Applications/灵眸.app/Contents/Resources/lingmou-collector" --json
"/Applications/灵眸.app/Contents/Resources/lingmou-collector" --json --refresh
```

默认在约 10 秒缓存新鲜时复用 `~/.ai-statusbar/collector-cache.json`，否则重新采集并更新缓存。`--refresh` 绕过缓存读取。`--status-only` 和 `--metrics-only` 是灵眸内部的分工模式，普通数据查询不要混用。

## 顶层 JSON

| 字段 | 含义 |
| --- | --- |
| `collected_at` | Unix 秒采集时间；用它判断数据新旧 |
| `updated_at` | 展示用更新时间文本 |
| `tools` | 工具状态、任务、健康状态与配额 |
| `usage` | 本机用量与速度，恒为本机 |
| `usage_merged` | 可选，多设备同步后的合并用量 |
| `sync` | 同步开关与来源状态 |
| `cost` | 可选，公开 API 单价估算与汇率 |

`usage.total`、`usage.tools`、`usage.models` 是今日聚合；`usage.weekly`、`usage.monthly` 分别是含今日的近 7 日和近 30 日。每项包含 `input`、`output`、`cache`。`daily_models` 提供逐日分模型计数，`heatmap` 提供活跃热力图。

`usage.speed.recent` 是最近请求明细，最多 1000 条；`models` 是最近请求的分模型速度；`sessions` 独立聚合数据库保留期内的会话，不受 1000 条明细上限影响。请求明细没有提示词、回答、代码或任务标题。

## 本地文件

| 路径 | 内容 |
| --- | --- |
| `~/.ai-statusbar/collector-cache.json` | 各前端共享的完整状态快照 |
| `~/.ai-statusbar/collector-metrics.json` | 用量、配额等统计缓存 |
| `~/.ai-statusbar/usage.sqlite` | 每日 Token 汇总和本机请求级速度明细 |
| `~/.ai-statusbar/task-history.json` | 最近 7 天、最多 200 条任务历史 |
| `~/.ai-statusbar/events-v1.json` | 可选本地事件接口，默认关闭 |
| `~/.ai-statusbar/settings.json` | 用户设置；不要读取、展示或分享其中可能敏感的内容 |

每日 Token 汇总长期保留；请求级速度明细默认 90 天，可在灵眸“设置 → 数据”调整或清空。多设备同步只包含日期、工具、模型和 Token 计数，不包含速度明细、任务标题或会话正文。

## 本地事件

只有在用户明确询问事件订阅时，才引导其在“设置 → 数据 → 本地事件接口”开启。单次读取：

```bash
"/Applications/灵眸.app/Contents/Resources/lingmou-collector" --events
```

`--follow` 会持续运行，不适合在前台一次性查询中调用。事件最多保留 500 条或 7 天，不是完整审计日志；游标出现 `gap:true` 时不能声称没有漏事件。
