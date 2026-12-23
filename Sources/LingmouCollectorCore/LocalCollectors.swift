import Foundation

struct LocalCollectors {
    let environment: CollectorEnvironment
    let settings: CollectorSettings
    let files: FileSupport
    let processes: ProcessSupport

    func kimi() -> RawToolState {
        let count = processes.count(named: "kimi") + processes.count(named: "kimi-code")
            + additionalKimiWebProcesses()
        // 桌面版在 Electron 内运行模型循环，不一定另起 kimi / kimi-code 进程。
        // 主程序名包含空格，按完整可执行文件后缀识别，不能把 Helper 或 Kimi Work 算进来。
        let desktopOn = processes.isAppRunning(executableName: "Kimi Code")
        let processOn = count > 0 || desktopOn
        let detail = desktopOn ? "桌面版在线" : "\(count) 个进程"
        var result = RawToolState(processOn: processOn, detail: detail)
        let root = environment.path(".kimi-code", "sessions")
        let stateFiles = files.files(atDepth: 3, under: root) { $0.hasSuffix("/state.json") }
        let window = TimeInterval(max(settings.busySeconds(for: "kimi"), 1_800))
        for statePath in stateFiles {
            let directory = (statePath as NSString).deletingLastPathComponent
            guard let metadata = files.read(statePath).flatMap(JSONValue.object) else {
                result.sourceError = "部分会话元数据不可读或格式不兼容"
                continue
            }
            let workDirectory = JSONValue.string(metadata["cwd"])
                ?? JSONValue.string(metadata["workDir"]) ?? ""
            let title =
                JSONValue.string(metadata["title"]).flatMap { $0.isEmpty ? nil : $0 }
                ?? URL(fileURLWithPath: workDirectory).lastPathComponent.nonempty
                ?? "(未命名会话)"
            let wireFiles = files.files(
                atDepth: 2,
                under: (directory as NSString).appendingPathComponent("agents")
            ) { $0.hasSuffix("/wire.jsonl") }
            guard let modified = wireFiles.compactMap(files.modificationTime).max() else {
                continue
            }
            let id = URL(fileURLWithPath: directory).lastPathComponent
            updateLatest(&result, title: title, timestamp: modified, sessionId: id)
            guard environment.now - modified <= window else { continue }
            applyKimiSignals(wireFiles, id: id, title: title, processOn: processOn, to: &result)
        }
        return result
    }

    /// Kimi Code Web can rewrite its process title to `kimi-cod`. Only accept a
    /// registered, heartbeating instance backed by the same real Kimi process.
    /// The registry proves service liveness, never that a particular session is busy.
    private func additionalKimiWebProcesses() -> Int {
        let root = environment.path(".kimi-code", "server", "instances")
        var pids = Set<Int32>()
        for path in files.files(atDepth: 1, under: root, where: { $0.hasSuffix(".json") }) {
            guard let instance = files.read(path).flatMap(JSONValue.object),
                  let rawPID = JSONValue.double(instance["pid"]),
                  rawPID > 0, let pid = Int32(exactly: rawPID),
                  let heartbeat = JSONValue.double(instance["heartbeat_at"]),
                  let started = JSONValue.double(instance["started_at"]),
                  (0...30).contains(environment.now - heartbeat / 1_000),
                  started <= heartbeat,
                  let identity = processes.identity(pid: pid),
                  ["kimi", "kimi-code"].contains(URL(fileURLWithPath: identity.path).lastPathComponent),
                  abs(identity.startedAt - started / 1_000) <= 5
            else { continue }
            // Normal CLI/Web titles already participate in the existing process count.
            if !processes.isNamed(pid: pid, basename: "kimi"),
               !processes.isNamed(pid: pid, basename: "kimi-code") {
                pids.insert(pid)
            }
        }
        return pids.count
    }

    func kimiWork() -> RawToolState {
        let appOn = processes.isAppRunning(executableName: "Kimi")
        var result = RawToolState(processOn: appOn, detail: appOn ? "App 在线" : "无进程")
        let support = environment.path("Library", "Application Support", "kimi-desktop")
        let statusesPath = (support as NSString).appendingPathComponent(
            "kimi-agent/conversation-statuses.json")
        let statuses = files.read(statusesPath).flatMap(JSONValue.object) ?? [:]
        let databasePath = (support as NSString).appendingPathComponent(
            "daimon-share/daimon/agents/main/sessions/hosted-logical/conversations.sqlite")
        guard let database = try? SQLiteDatabase(path: databasePath, readOnly: true),
            let columns = try? database.columns(in: "conversations"),
            Set(["conversation_key", "title", "updated_at_ms"]).isSubset(of: columns)
        else {
            // 会话库归 Kimi App 维护：App 未运行时残留 WAL 或退出瞬间的锁会让只读
            // 打开暂时失败，属于预期状态，不上报错误（前端按未运行隐藏该项）；
            // App 在线却读不到才提示用户排查。
            if appOn, files.manager.fileExists(atPath: databasePath) {
                result.sourceError = "会话数据库不可读或格式不兼容"
            }
            return result
        }
        // 新版 Kimi（3.2.4+ 这代）不再把 running 维护进状态文件（只在 blocked 等场景
        // 写入）；运行态改为读会话库的 kernel_session_dir——内嵌 kimi-code 运行时的
        // 会话目录，用与 Kimi Code 相同的 wire.jsonl 未闭合 step/tool 判定，
        // main 与 swarm 子代理（agents/agent-N）任一在跑即算运行中。
        let sessionColumn = columns.contains("kernel_session_dir") ? ", kernel_session_dir" : ""
        guard let rows = try? database.query(
            """
            SELECT conversation_key, title, updated_at_ms / 1000.0 AS timestamp\(sessionColumn)
            FROM conversations
            WHERE title != ''
            ORDER BY updated_at_ms DESC
            """)
        else {
            if appOn { result.sourceError = "无法查询会话数据库" }
            return result
        }
        let window = TimeInterval(max(settings.busySeconds(for: "kimi-work"), 1_800))
        for row in rows {
            guard let id = row["conversation_key"]?.string,
                let title = row["title"]?.string,
                let timestamp = row["timestamp"]?.double
            else { continue }
            updateLatest(&result, title: title, timestamp: timestamp)
            // 旧库存裸 id、新库存完整 key（agent:main:main:conversation:<uuid>），双形式兼容，
            // 避免拼出双重前缀导致状态文件永远匹配不上。
            let statusKey = id.hasPrefix("agent:")
                ? id : "agent:main:main:conversation:\(id)"
            if appOn, JSONValue.string(statuses[statusKey]) == "running" {
                result.busy.append(BusyItem(id: id, title: title))
                continue
            }
            guard let sessionDir = row["kernel_session_dir"]?.string else { continue }
            let wireFiles = files.files(
                atDepth: 2,
                under: (sessionDir as NSString).appendingPathComponent("agents")
            ) { $0.hasSuffix("/wire.jsonl") }
            applyKimiSignals(wireFiles, id: id, title: title, processOn: appOn, to: &result)
        }
        return result
    }

    private struct KimiSignal {
        var busy = false
        var ended: TimeInterval?
    }

    private func applyKimiSignals(_ paths: [String], id: String, title: String,
                                  processOn: Bool, to result: inout RawToolState) {
        let signals = paths.filter {
            environment.now - (files.modificationTime($0) ?? 0) <= 1_800
        }.map { ($0, kimiSignal($0)) }
        if signals.contains(where: { $0.1.busy }) {
            if processOn { result.busy.append(BusyItem(id: id, title: title)) }
        } else if let ended = signals.first(where: {
            URL(fileURLWithPath: $0.0).deletingLastPathComponent().lastPathComponent == "main"
        })?.1.ended {
            result.activities.append(TaskActivity(id: "\(id):ended:\(ended)", sessionId: id,
                                                  title: title, phase: "ended", updatedAt: ended))
        }
    }

    private func kimiSignal(_ path: String) -> KimiSignal {
        // Ignore large context snapshots; only wire lifecycle records carry state.
        let objects = files.readTail(path, bytes: 1 << 20).split(whereSeparator: \.isNewline)
            .filter { $0.contains("context.append_loop_event") || $0.contains("turn.prompt") }
            .compactMap { JSONValue.object(from: String($0)) }
        var steps = Set<String>(), tools = Set<String>()
        var turn: String?
        var promptPending = false
        var ended: TimeInterval?
        for object in objects {
            if JSONValue.string(object["type"]) == "turn.prompt" {
                steps.removeAll(); tools.removeAll(); ended = nil; turn = nil
                promptPending = true
                continue
            }
            guard JSONValue.string(object["type"]) == "context.append_loop_event",
                  let event = object["event"] as? JSONObject,
                  let type = JSONValue.string(event["type"]) else { continue }
            if type == "tool.result" {
                if let id = JSONValue.string(event["toolCallId"]) { tools.remove(id) }
                continue
            }
            if let next = JSONValue.string(event["turnId"]), next != turn {
                turn = next; steps.removeAll(); tools.removeAll(); ended = nil
            }
            if type == "step.begin", let id = JSONValue.string(event["uuid"]) {
                steps.insert(id); promptPending = false; ended = nil
            }
            if type == "step.end", let id = JSONValue.string(event["uuid"]) {
                steps.remove(id)
                if JSONValue.string(event["finishReason"]) == "end_turn",
                   let time = JSONValue.double(object["time"]) {
                    ended = time / 1_000; promptPending = false
                }
            }
            if type == "tool.call", let id = JSONValue.string(event["toolCallId"]) {
                tools.insert(id); ended = nil
            }
        }
        return KimiSignal(busy: promptPending || !steps.isEmpty || !tools.isEmpty, ended: ended)
    }

    func claude() -> RawToolState {
        // 桌面版托管的 CLI 位于 Application Support/Claude*/claude-code/ 下，
        // 其会话由 claudeDesktop() 上报，这里排除避免同一会话双份忙碌。
        let count = processes.count(named: "claude", excluding: ["Claude.app/", "/claude-code/"])
        var result = RawToolState(processOn: count > 0, detail: "\(count) 个进程")
        let root = environment.path(".claude", "projects")
        let window = TimeInterval(max(settings.busySeconds(for: "claude"), 1_800))
        for path in files.files(atDepth: 2, under: root, where: { $0.hasSuffix(".jsonl") }) {
            guard let modified = files.modificationTime(path), environment.now - modified < 86_400
            else {
                continue
            }
            var title: String?
            var lastType: String?
            var lastKinds: [String] = []
            var lastStopReason: String?
            var lastMessageTime: TimeInterval = modified
            guard files.manager.isReadableFile(atPath: path) else {
                result.sourceError = "部分会话日志不可读取"
                continue
            }
            let text = files.readTail(path, bytes: 1 << 20)
            // 桌面版会话的转写同样落在 ~/.claude/projects，其忙碌/结束/最近
            // 全部由 claudeDesktop() 上报；以尾部最后一条 entrypoint 判定当前
            // 宿主并跳过桌面会话，避免同一回合重复出现（之后在终端恢复的
            // 会话末条 entrypoint 不再是桌面，仍归本组）。
            let entrypointMarker = "\"entrypoint\":\""
            if let range = text.range(of: entrypointMarker, options: .backwards),
                text[range.upperBound...].hasPrefix("claude-desktop") { continue }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !text.split(whereSeparator: \.isNewline).contains(where: { JSONValue.object(from: String($0)) != nil }) {
                result.sourceError = "部分会话日志格式不兼容"
                continue
            }
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = String(raw)
                if line.contains("\"ai-title\""), let object = JSONValue.object(from: line),
                    let value = JSONValue.string(object["aiTitle"]), !value.isEmpty
                {
                    title = value
                    continue
                }
                guard line.contains("\"user\"") || line.contains("\"assistant\""),
                    let object = JSONValue.object(from: line),
                    let type = JSONValue.string(object["type"]),
                    ["user", "assistant"].contains(type)
                else { continue }
                lastType = type
                lastStopReason = JSONValue.string((object["message"] as? JSONObject)?["stop_reason"])
                lastMessageTime = DateSupport.timestamp(object["timestamp"]) ?? modified
                if let message = object["message"] as? JSONObject,
                    let content = message["content"] as? [JSONObject]
                {
                    lastKinds = content.compactMap { JSONValue.string($0["type"]) }
                } else {
                    lastKinds = ["text"]
                }
            }
            if title == nil {
                let encoded = URL(fileURLWithPath: path).deletingLastPathComponent()
                    .lastPathComponent
                title =
                    encoded.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                    .split(separator: "-").last.map(String.init) ?? "(未命名会话)"
            }
            guard let title else { continue }
            updateLatest(&result, title: title, timestamp: modified)
            if lastType == "assistant", lastStopReason == "end_turn" {
                let id = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                result.activities.append(TaskActivity(
                    id: "\(id):ended:\(lastMessageTime)", sessionId: id, title: title,
                    phase: "ended", updatedAt: lastMessageTime))
            }
            if count > 0, environment.now - modified <= window,
                lastStopReason != "end_turn", lastType == "user" || lastKinds.contains("tool_use")
            {
                result.busy.append(
                    BusyItem(
                        id: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                        title: title)
                )
            }
        }
        return result
    }

    /// Claude 桌面版：应用在线状态 + Code 标签页会话。
    /// 每个桌面会话进程在 ~/.claude/sessions/<pid>.json 实时登记 busy/idle
    /// （hostSessionId / claude-desktop entrypoint 与终端 CLI 区分），PID 与启动时间
    /// 核验用于清理崩溃残留；claude-code-sessions 下的 local_*.json 提供含已退出
    /// 会话在内的标题与最近活动。普通聊天页没有可靠的本地忙碌信号，不据此判忙。
    func claudeDesktop() -> RawToolState {
        let appOn = processes.isAppRunning(executableName: "Claude")
        var result = RawToolState(processOn: appOn, detail: appOn ? "App 在线" : "无进程")
        var liveSessions = 0
        for path in files.files(atDepth: 1, under: environment.path(".claude", "sessions"),
                                where: { $0.hasSuffix(".json") }) {
            guard let record = files.read(path).flatMap(JSONValue.object) else {
                result.sourceError = "部分会话登记不可读或格式不兼容"
                continue
            }
            let hostId = JSONValue.string(record["hostSessionId"])
            let entrypoint = JSONValue.string(record["entrypoint"]) ?? ""
            guard hostId != nil || entrypoint.hasPrefix("claude-desktop"),
                let rawPID = JSONValue.double(record["pid"]), rawPID > 0,
                let pid = Int32(exactly: rawPID),
                let identity = processes.identity(pid: pid),
                URL(fileURLWithPath: identity.path).lastPathComponent == "claude"
            else { continue }
            if let started = JSONValue.double(record["startedAt"]),
                abs(identity.startedAt - started / 1_000) > 5
            { continue }
            liveSessions += 1
            let id =
                hostId ?? JSONValue.string(record["sessionId"])
                ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let name = JSONValue.string(record["name"]).flatMap { $0.isEmpty ? nil : $0 }
            let updatedAt = (JSONValue.double(record["updatedAt"]) ?? 0) / 1_000
            if let name, updatedAt > 0 {
                updateLatest(&result, title: name, timestamp: updatedAt, sessionId: id)
            }
            if JSONValue.string(record["status"]) == "busy" {
                result.busy.append(BusyItem(id: id, title: name ?? "(未命名会话)"))
            } else if let name {
                // 状态由 busy 转 idle 即一轮结束；statusUpdatedAt 只在转换时推进，
                // 同一轮结束只产生一条记录，全新空会话没有名称不会误报。
                let statusAt = (JSONValue.double(record["statusUpdatedAt"])
                    ?? JSONValue.double(record["updatedAt"]) ?? 0) / 1_000
                if statusAt > 0, environment.now - statusAt <= 1_800 {
                    result.activities.append(TaskActivity(
                        id: "\(id):ended:\(statusAt)", sessionId: id, title: name,
                        phase: "ended", updatedAt: statusAt))
                }
            }
        }
        result.processOn = appOn || liveSessions > 0
        if !appOn, liveSessions > 0 { result.detail = "\(liveSessions) 个会话" }
        // 会话记录（含已退出会话）提供标题与最近活动；已归档的不参与展示。
        // 官方与第三方登录配置目录（Claude / Claude-3p）都扫描。
        for variant in ["Claude-3p", "Claude"] {
            let root = environment.path(
                "Library", "Application Support", variant, "claude-code-sessions")
            for path in files.files(atDepth: 3, under: root, where: {
                let file = URL(fileURLWithPath: $0).lastPathComponent
                return file.hasPrefix("local_") && file.hasSuffix(".json")
            }) {
                guard let record = files.read(path).flatMap(JSONValue.object),
                    JSONValue.bool(record["isArchived"]) != true,
                    let activity = JSONValue.double(record["lastActivityAt"]), activity > 0
                else { continue }
                let title =
                    JSONValue.string(record["title"]).flatMap { $0.isEmpty ? nil : $0 }
                    ?? JSONValue.string(record["cwd"]).flatMap {
                        URL(fileURLWithPath: $0).lastPathComponent.nonempty
                    } ?? "(未命名会话)"
                updateLatest(&result, title: title, timestamp: activity / 1_000,
                             sessionId: JSONValue.string(record["sessionId"]))
            }
        }
        return result
    }

    func dsh() -> RawToolState {
        // 三种运行形态：桌面端 DeepSeek Harness.app、npx 的 node_modules/.bin/dsh、
        // 直装的 */bin/dsh（如 ~/.local/bin/dsh）
        let desktopOn = processes.isAppRunning(executableName: "DeepSeek Harness")
        let count = processes.count(matchingAny: [".bin/dsh", "/bin/dsh"])
        var result = RawToolState(
            processOn: desktopOn || count > 0,
            detail: desktopOn ? "桌面端在线" : (count > 0 ? "Web 在线" : "无进程"))
        let window = TimeInterval(settings.busySeconds(for: "dsh"))
        // 投影缓存：dsh web 端实时维护的会话投影（标题/进行中的 step/待回工具调用），
        // 与 session.jsonl.zstd 事件流同步落盘，免解压即可拿到 busy 信号。
        // 新版按会话分文件存放在 session_projcache/sessions/session-*.json
        // （record.rows / record.identity）；旧版是单一 session_projcache.json。
        var titles: [String: String] = [:]
        var projectionFresh: [String: Bool] = [:]
        var cacheModified: TimeInterval?
        var parsedAny = false
        func applySession(id: String, rows: JSONObject, identity: JSONObject, modified: TimeInterval?) {
            parsedAny = true
            func rowValue(_ key: String) -> Any? {
                (rows[key] as? JSONObject)?["val"]
            }
            let title =
                JSONValue.string(rowValue("title")).flatMap({ $0.isEmpty ? nil : $0 })
                ?? JSONValue.string(identity["cwd"]).flatMap {
                    URL(fileURLWithPath: $0).lastPathComponent.nonempty
                } ?? "(未命名会话)"
            titles[id] = title
            let metadata = rowValue("sessionListMetadata") as? JSONObject ?? [:]
            let milliseconds =
                JSONValue.double(metadata["lastPromptAt"])
                ?? JSONValue.double(identity["createdAt"])
            if let milliseconds {
                updateLatest(&result, title: title, timestamp: milliseconds / 1_000)
            }
            let stats = rowValue("sessionStats") as? JSONObject ?? [:]
            let openStep =
                stats["openStep"] != nil && !(stats["openStep"] is NSNull)
            let pendingCalls = (stats["pendingCalls"] as? JSONObject)?.isEmpty == false
            let fresh = modified.map { environment.now - $0 <= window } ?? false
            projectionFresh[id] = fresh
            // 进程退出可能留下永久 openStep：仅当该会话投影在窗口期内才采信
            if result.processOn, fresh, openStep || pendingCalls {
                result.busy.append(BusyItem(id: id, title: title))
                if let modified {
                    result.activities.append(TaskActivity(
                        id: "\(id):working:\(modified)", sessionId: id, title: title,
                        phase: "working", updatedAt: modified))
                }
            } else {
                // 完成事件：turnBoundary.lastStepBoundary.kind == "end" 且没有进行中的
                // step。投影没有结束时间戳，updatedAt 用文件 mtime；id 带边界 seq，
                // 同一轮结束只产生一条记录，后续无关写入不会重复通知。
                let boundary = rowValue("turnBoundary") as? JSONObject ?? [:]
                let lastBoundary = boundary["lastStepBoundary"] as? JSONObject
                if JSONValue.string(lastBoundary?["kind"]) == "end",
                    JSONValue.int(boundary["lastTurn"]) ?? 0 > 0
                {
                    let seq = JSONValue.int(lastBoundary?["seq"]) ?? 0
                    let endedAt = modified ?? (milliseconds.map { $0 / 1_000 } ?? environment.now)
                    result.activities.append(TaskActivity(
                        id: "\(id):ended:\(seq)", sessionId: id, title: title,
                        phase: "ended", updatedAt: endedAt))
                }
            }
        }
        let cacheDirectory = environment.path(".dsh", "storages", "session_projcache", "sessions")
        let projectionFiles = files.files(atDepth: 1, under: cacheDirectory) {
            $0.hasSuffix(".json")
        }
        if !projectionFiles.isEmpty {
            for path in projectionFiles {
                let modified = files.modificationTime(path)
                if let modified { cacheModified = max(cacheModified ?? 0, modified) }
                let id = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                guard let root = files.read(path).flatMap(JSONValue.object),
                    let record = root["record"] as? JSONObject,
                    let rows = record["rows"] as? JSONObject
                else { continue }
                applySession(id: id, rows: rows,
                             identity: record["identity"] as? JSONObject ?? [:],
                             modified: modified)
            }
            if !parsedAny {
                result.sourceError = "会话投影缓存不可读或格式不兼容"
            }
        } else {
            let cachePath = environment.path(".dsh", "storages", "session_projcache.json")
            cacheModified = files.modificationTime(cachePath)
            if let root = files.read(cachePath).flatMap(JSONValue.object),
                let tables = root["tables"] as? JSONObject,
                let sessions = tables["sessions"] as? JSONObject
            {
                for (id, entry) in sessions {
                    guard let entry = entry as? JSONObject else { continue }
                    applySession(id: id, rows: entry["rows"] as? JSONObject ?? [:],
                                 identity: entry["identity"] as? JSONObject ?? [:],
                                 modified: cacheModified)
                }
            }
            else if files.manager.fileExists(atPath: cachePath) {
                result.sourceError = "会话投影缓存不可读或格式不兼容"
            }
        }
        // projcache 滞后/缺失时的备份：事件流文件在 busy 窗口内有写入即视为进行中
        let sessionFiles = files.files(atDepth: 3, under: environment.path(".dsh", "sessions")) {
            $0.hasSuffix("/session.jsonl.zstd")
        }
        var knownBusy = Set(result.busy.map(\.id))
        for path in sessionFiles {
            guard let modified = files.modificationTime(path) else { continue }
            result.activity = max(result.activity, modified)
            let id = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
            if !(projectionFresh[id] ?? false), result.processOn,
                environment.now - modified <= window,
                knownBusy.insert(id).inserted
            {
                let title = titles[id] ?? "(进行中会话)"
                result.busy.append(BusyItem(id: id, title: title))
                result.activities.append(TaskActivity(
                    id: "\(id):working:\(modified)", sessionId: id, title: title,
                    phase: "working", updatedAt: modified))
            }
        }
        if let cacheModified {
            result.activity = max(result.activity, cacheModified)
        }
        if result.latest == nil,
            let latestFile = sessionFiles.max(by: {
                files.modificationTime($0) ?? 0 < files.modificationTime($1) ?? 0
            }),
            let modified = files.modificationTime(latestFile)
        {
            let slug = URL(fileURLWithPath: latestFile).deletingLastPathComponent()
                .deletingLastPathComponent().lastPathComponent
            let title =
                slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                .split(separator: "-").last.map(String.init) ?? "(未命名会话)"
            updateLatest(&result, title: title, timestamp: modified)
        }
        return result
    }

    func hermes() -> RawToolState {
        let appCount = processes.count(named: "Hermes") + processes.count(named: "hermes")
        let heartbeat = environment.path(".hermes", "state", "gateway.heartbeat")
        let gatewayAlive =
            files.modificationTime(heartbeat).map { environment.now - $0 < 120 } ?? false
        var result = RawToolState(
            processOn: appCount > 0 || gatewayAlive,
            detail: appCount > 0 || gatewayAlive ? "在线" : "无进程"
        )
        let path = environment.path(".hermes", "state.db")
        guard let database = try? SQLiteDatabase(path: path, readOnly: true),
            let sessionColumns = try? database.columns(in: "sessions")
        else {
            if files.manager.fileExists(atPath: path) {
                result.sourceError = "会话数据库不可读或格式不兼容"
            }
            return result
        }
        if let row = try? database.query(
            """
            SELECT title, started_at FROM sessions
            WHERE archived = 0 AND title IS NOT NULL AND title != ''
            ORDER BY started_at DESC LIMIT 1
            """
        ).first, let title = row["title"]?.string, let timestamp = row["started_at"]?.double {
            result.latest = LatestItem(title: title, timestamp: timestamp)
        }
        var activity =
            (try? database.query("SELECT MAX(last_seen) AS activity FROM session_model_usage")
                .first?[
                    "activity"]?.double) ?? 0
        if sessionColumns.contains("last_activity_at"),
            let projected = try? database.query(
                "SELECT MAX(last_activity_at) AS activity FROM sessions"
            ).first?["activity"]?.double
        {
            activity = max(activity, projected)
        }
        result.activity = activity

        // Modern Hermes persists a final assistant row and an active turn lease.
        // Usage timestamps are historical evidence, never an ongoing turn signal.
        if let messageColumns = try? database.columns(in: "messages"),
           Set(["id", "session_id", "role", "timestamp", "finish_reason", "tool_calls"])
            .isSubset(of: messageColumns),
           Set(["id", "title", "archived"]).isSubset(of: sessionColumns) {
            collectHermesTurns(database, into: &result)
            return result
        }

        // 回合租约：回合开始即写入、进行中持续续期、结束即删除，
        // 是"正在执行回合"的实时信号（conversation_id 为压缩轮转的血缘根）。
        var leaseBusy: [BusyItem] = []
        var untitledLeaseIds: [String] = []
        if let leaseColumns = try? database.columns(in: "session_turn_leases"),
            Set(["conversation_id", "expires_at"]).isSubset(of: leaseColumns)
        {
            let rows =
                (try? database.query(
                    """
                    SELECT l.conversation_id AS id, s.title AS title
                    FROM session_turn_leases l LEFT JOIN sessions s ON s.id = l.conversation_id
                    WHERE l.expires_at > ?
                    """,
                    binds: [.real(environment.now)])) ?? []
            for row in rows {
                guard let id = row["id"]?.string else { continue }
                if let title = row["title"]?.string, !title.isEmpty {
                    leaseBusy.append(BusyItem(id: id, title: title))
                } else {
                    untitledLeaseIds.append(id)
                }
            }
        }
        // 会话活动心跳：回合内各节点触碰、至多 30 秒落库一次，
        // 覆盖全新会话首轮（sessions 行尚未建、跳过租约）的场景。
        var heartbeatBusy: [BusyItem] = []
        if sessionColumns.contains("last_activity_at") {
            let rows =
                (try? database.query(
                    """
                    SELECT id, title FROM sessions
                    WHERE last_activity_at > ? AND archived = 0
                        AND title IS NOT NULL AND title != ''
                    """,
                    binds: [.real(environment.now - 90)])) ?? []
            heartbeatBusy = rows.compactMap { row in
                guard let id = row["id"]?.string, let title = row["title"]?.string else {
                    return nil
                }
                return BusyItem(id: id, title: title)
            }
        }
        // 模型调用完成窗口：老 schema 或无租约路径的兜底。
        var usageBusy: [BusyItem] = []
        if let usageColumns = try? database.columns(in: "session_model_usage"),
            usageColumns.contains("last_seen"),
            Set(["id", "title", "archived"]).isSubset(of: sessionColumns)
        {
            let rows =
                (try? database.query(
                    """
                    SELECT DISTINCT s.id AS id, s.title AS title FROM sessions s
                    JOIN session_model_usage u ON u.session_id = s.id
                    WHERE u.last_seen > ? AND s.archived = 0 AND s.title IS NOT NULL AND s.title != ''
                    ORDER BY u.last_seen DESC
                    """,
                    binds: [.real(environment.now - TimeInterval(settings.busySeconds(for: "hermes")))]))
                ?? []
            usageBusy = rows.compactMap { row in
                guard let id = row["id"]?.string, let title = row["title"]?.string else {
                    return nil
                }
                return BusyItem(id: id, title: title)
            }
        }
        var seen: Set<String> = []
        result.busy = (leaseBusy + heartbeatBusy + usageBusy).filter {
            seen.insert($0.id).inserted
        }
        // 血缘根在压缩轮转后可能查无标题；该回合的当前 segment
        // 已由心跳/用量层覆盖，仅在无其他信号时用最近会话名兜底。
        if result.busy.isEmpty, !untitledLeaseIds.isEmpty {
            let fallback = result.latest?.title ?? "(进行中会话)"
            result.busy = untitledLeaseIds.map { BusyItem(id: $0, title: fallback) }
        }
        if result.busy.isEmpty, let latest = result.latest {
            let pids = processes.pids(matching: "hermes_cli")
            if transientConnections(pids: pids)["python", default: 0] > 0 {
                result.busy = [BusyItem(id: "conn-hermes", title: latest.title)]
            }
        }
        return result
    }

    private func collectHermesTurns(_ database: SQLiteDatabase, into result: inout RawToolState) {
        var leased = Set<String>()
        if let columns = try? database.columns(in: "session_turn_leases"), !columns.isEmpty {
            guard Set(["conversation_id", "expires_at"]).isSubset(of: columns),
                  let leaseRows = try? database.query(
                    "SELECT conversation_id AS id FROM session_turn_leases WHERE expires_at > ?",
                    binds: [.real(environment.now)]) else {
                result.sourceError = "无法读取回合租约"; return
            }
            leased = Set(leaseRows.compactMap { $0["id"]?.string })
        }
        guard let rows = try? database.query("""
            SELECT s.id, s.title, m.role, m.timestamp, m.finish_reason, m.tool_calls
            FROM sessions s JOIN messages m ON m.id =
                (SELECT MAX(id) FROM messages WHERE session_id = s.id)
            WHERE s.archived = 0 AND m.timestamp > ?
            """, binds: [.real(environment.now - 86_400)]) else {
            result.sourceError = "无法读取回合消息"; return
        }
        var seen = Set<String>()
        for row in rows {
            guard let id = row["id"]?.string, let time = row["timestamp"]?.double else { continue }
            seen.insert(id)
            let title = row["title"]?.string?.nonempty ?? "(进行中会话)"
            updateLatest(&result, title: title, timestamp: time)
            let role = row["role"]?.string ?? ""
            let reason = row["finish_reason"]?.string ?? ""
            let calls = row["tool_calls"]?.string ?? ""
            let pendingTools = !["", "null", "[]"].contains(calls)
            if leased.contains(id) {
                result.busy.append(BusyItem(id: id, title: title))
            } else if role == "assistant", !pendingTools,
                      ["stop", "end_turn", "length", "error", "agent_error", "content_filter"].contains(reason) {
                let phase = ["error", "agent_error", "content_filter"].contains(reason) ? "interrupted" : "ended"
                result.activities.append(TaskActivity(id: "\(id):\(phase):\(time)", sessionId: id,
                                                      title: title, phase: phase, updatedAt: time))
            } else if result.processOn, environment.now - time <= 1_800,
                      role == "user" || role == "tool" || pendingTools {
                result.busy.append(BusyItem(id: id, title: title))
            }
        }
        // A new/rotated conversation can acquire its lease before the first row exists.
        for id in leased.subtracting(seen) {
            result.busy.append(BusyItem(id: id, title: "(进行中会话)"))
        }
    }

    func zcode() -> RawToolState {
        let cliCount = processes.count(named: "zcode-cli")
        let appOn = processes.count(named: "ZCode") > 0
        var result = RawToolState(
            processOn: cliCount > 0 || appOn, detail: appOn ? "App 在线" : "无进程")
        let zcode = environment.path(".zcode")
        let version = files.children(of: zcode).filter {
            URL(fileURLWithPath: $0).lastPathComponent.hasPrefix("v")
        }
        .max { files.modificationTime($0) ?? 0 < files.modificationTime($1) ?? 0 }
        let databasePath =
            version.map { ($0 as NSString).appendingPathComponent("tasks-index.sqlite") }
            ?? environment.path(".zcode", "v2", "tasks-index.sqlite")
        var titles: [String: String] = [:]
        if let database = try? SQLiteDatabase(path: databasePath, readOnly: true),
            let columns = try? database.columns(in: "tasks"),
            Set(["task_id", "title", "updated_at"]).isSubset(of: columns)
        {
            if let rows = try? database.query("SELECT task_id, title FROM tasks WHERE deleted=0") {
                for row in rows {
                    if let id = row["task_id"]?.string {
                        titles[id] = row["title"]?.string ?? "(未知任务)"
                    }
                }
            }
            if let row = try? database.query(
                "SELECT title, updated_at/1000.0 AS timestamp FROM tasks WHERE deleted=0 ORDER BY updated_at DESC LIMIT 1"
            ).first,
                let title = row["title"]?.string, let timestamp = row["timestamp"]?.double
            {
                result.latest = LatestItem(title: title, timestamp: timestamp)
            }
        }
        else if result.processOn && files.manager.fileExists(atPath: databasePath) {
            result.sourceError = "会话索引数据库不可读或格式不兼容"
        }
        let sessionDatabase = try? SQLiteDatabase(
            path: environment.path(".zcode", "cli", "db", "db.sqlite"), readOnly: true)
        // The task index is a sidebar projection. If it is being replaced during
        // an update, the primary session table still has the same IDs and titles.
        var usedPrimarySessionFallback = false
        if result.sourceError != nil, let database = sessionDatabase,
           let columns = try? database.columns(in: "session"),
           Set(["id", "title", "time_updated"]).isSubset(of: columns),
           let sessions = try? database.query(
                "SELECT id, title, time_updated FROM session WHERE id NOT LIKE 'sess_subagent_%'") {
            for row in sessions {
                guard let id = row["id"]?.string else { continue }
                let title = row["title"]?.string?.nonempty ?? "(未知任务)"
                titles[id] = title
                if let updated = row["time_updated"]?.double {
                    updateLatest(&result, title: title, timestamp: updated / 1_000)
                }
            }
            usedPrimarySessionFallback = true
        }
        if let database = sessionDatabase,
           let columns = try? database.columns(in: "turn_usage"),
           Set(["session_id", "turn_id", "status", "started_at", "completed_at"]).isSubset(of: columns),
           let rows = try? database.query("""
                SELECT t.session_id, t.turn_id, t.status, t.started_at, t.completed_at
                FROM turn_usage t WHERE t.started_at > ?
                  AND t.session_id NOT LIKE 'sess_subagent_%'
                  AND NOT EXISTS (SELECT 1 FROM turn_usage newer
                    WHERE newer.session_id = t.session_id AND newer.started_at > t.started_at)
                """, binds: [.real((environment.now - 86_400) * 1_000)]) {
            if usedPrimarySessionFallback { result.sourceError = nil }
            let messageColumns = (try? database.columns(in: "message")) ?? []
            let hasMessages = Set(["session_id", "time_created", "data"]).isSubset(of: messageColumns)
            // A just-submitted user message can precede its running row. Recent
            // ZCode also stores runtime reminders/compaction as role=user; only
            // real input may reopen a completed turn, including late anchored writes.
            let onsetQuery = hasMessages ? """
                SELECT m.session_id, MAX(m.time_created) / 1000.0 AS time FROM message m
                WHERE m.time_created > ? AND CASE WHEN json_valid(m.data) THEN
                    json_extract(m.data, '$.role') = 'user'
                    AND COALESCE(json_extract(m.data, '$.synthetic'), 0) = 0
                    AND COALESCE(json_extract(m.data, '$.visibility'), '') NOT IN ('model-only', 'hidden')
                    AND COALESCE(json_extract(m.data, '$.semantics.origin'), 'real_user') = 'real_user'
                    AND COALESCE(json_extract(m.data, '$.semantics.uiVisibility'), '') != 'hidden'
                    AND NOT EXISTS (SELECT 1 FROM turn_usage ended
                        WHERE ended.session_id = m.session_id
                          AND ended.turn_id = json_extract(m.data, '$.anchor.turnId')
                          AND ended.status IN ('completed', 'error', 'cancelled')
                          AND ended.completed_at IS NOT NULL)
                    ELSE 0 END
                GROUP BY m.session_id
                """ : """
                SELECT session_id, MAX(time_updated) / 1000.0 AS time FROM part
                WHERE time_updated > ? GROUP BY session_id
                """
            let parts = (try? database.query(onsetQuery, binds: [
                .real((environment.now - TimeInterval(settings.busySeconds(for: "zcode"))) * 1_000)])) ?? []
            var pendingParts = Dictionary(parts.compactMap { row -> (String, Double)? in
                guard let id = row["session_id"]?.string, !id.hasPrefix("sess_subagent_"), let time = row["time"]?.double else { return nil }
                return (id, time)
            }, uniquingKeysWith: max)
            // 3.x admits input before creating a message/turn. Queued input only
            // starts work once promoted; cancelled/discarded/failed input never does.
            let inputColumns = (try? database.columns(in: "session_input")) ?? []
            if Set(["session_id", "delivery", "status", "time_created", "time_updated",
                    "promoted_message_id"]).isSubset(of: inputColumns),
               hasMessages, messageColumns.contains("id") {
                let inputs = (try? database.query("""
                    SELECT i.session_id,
                        MAX(CASE WHEN i.status = 'promoted' THEN i.time_updated ELSE i.time_created END)
                            / 1000.0 AS time
                    FROM session_input i
                    WHERE (CASE WHEN i.status = 'promoted' THEN i.time_updated ELSE i.time_created END) > ?
                      AND ((i.status = 'admitted' AND i.delivery = 'startNow')
                        OR (i.status = 'promoted' AND i.delivery IN ('startNow', 'queue')))
                      AND NOT EXISTS (SELECT 1 FROM message m WHERE m.id = i.promoted_message_id
                        AND m.session_id = i.session_id)
                    GROUP BY i.session_id
                    """, binds: [.real((environment.now - TimeInterval(settings.busySeconds(for: "zcode"))) * 1_000)])) ?? []
                for input in inputs {
                    guard let id = input["session_id"]?.string, !id.hasPrefix("sess_subagent_"),
                          let time = input["time"]?.double else { continue }
                    pendingParts[id] = max(pendingParts[id] ?? 0, time)
                }
            }
            for row in rows {
                guard let id = row["session_id"]?.string, let started = row["started_at"]?.double else { continue }
                let status = row["status"]?.string ?? ""
                let time = (row["completed_at"]?.double ?? started) / 1_000
                let title = titles[id] ?? "(未知任务)"
                let partTime = pendingParts.removeValue(forKey: id) ?? 0
                updateLatest(&result, title: title, timestamp: max(time, partTime))
                if partTime > time, status != "running", result.processOn {
                    result.busy.append(BusyItem(id: id, title: title))
                } else if status == "running", result.processOn, environment.now - time <= 10_800 {
                    result.busy.append(BusyItem(id: id, title: title))
                } else if ["completed", "error", "cancelled"].contains(status), row["completed_at"]?.double != nil {
                    let phase = status == "completed" ? "ended" : "interrupted"
                    result.activities.append(TaskActivity(id: "\(id):\(phase):\(row["turn_id"]?.string ?? "")",
                        sessionId: id, title: title, phase: phase, updatedAt: time))
                }
            }
            if result.processOn {
                for (id, time) in pendingParts {
                    let title = titles[id] ?? "(未知任务)"
                    updateLatest(&result, title: title, timestamp: time)
                    result.busy.append(BusyItem(id: id, title: title))
                }
            }
            return result
        }
        let cli = environment.path(".zcode", "cli")
        var activity: [String: TimeInterval] = [:]
        for path in files.files(
            atDepth: 1, under: (cli as NSString).appendingPathComponent("rollout"),
            where: { $0.hasSuffix(".jsonl") })
        {
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            guard name.hasPrefix("model-io-sess_"), let time = files.modificationTime(path) else {
                continue
            }
            let id = String(name.dropFirst("model-io-".count))
            if !id.hasPrefix("sess_subagent_") { activity[id] = max(activity[id] ?? 0, time) }
        }
        for path in files.children(of: (cli as NSString).appendingPathComponent("artifacts")) {
            let id = URL(fileURLWithPath: path).lastPathComponent
            if id.hasPrefix("sess_"), !id.hasPrefix("sess_subagent_"),
                let time = files.modificationTime(path)
            {
                activity[id] = max(activity[id] ?? 0, time)
            }
        }
        for path in files.files(
            under: (cli as NSString).appendingPathComponent("agents"),
            where: { !$1 && $0.hasSuffix("/transcript.jsonl") })
        {
            let id = URL(fileURLWithPath: path).deletingLastPathComponent()
                .deletingLastPathComponent()
                .lastPathComponent
            if id.hasPrefix("sess_"), !id.hasPrefix("sess_subagent_"),
                let time = files.modificationTime(path)
            {
                activity[id] = max(activity[id] ?? 0, time)
            }
        }
        // part 表实时活动 + turn_usage 完成戳：用户消息提交即落库、
        // 每个 part 完成即落库，而 turn_usage 在回合结束时写入完成时间。
        // "活动晚于该会话最近一次回合完成" 即有新回合在跑——开始/结束都
        // 是轮询间隔级，且长生成期间无需窗口续命（活动恒晚于旧完成戳）。
        var turnFinished: [String: TimeInterval] = [:]
        var usageDatabaseAvailable = false
        let horizon = environment.now - TimeInterval(settings.busySeconds(for: "zcode"))
        if let database = try? SQLiteDatabase(
            path: environment.path(".zcode", "cli", "db", "db.sqlite"), readOnly: true),
            let partColumns = try? database.columns(in: "part"),
            Set(["session_id", "time_updated"]).isSubset(of: partColumns)
        {
            usageDatabaseAvailable = true
            let partRows =
                (try? database.query(
                    """
                    SELECT session_id, MAX(time_updated) / 1000.0 AS activity FROM part
                    WHERE time_updated > ? AND session_id NOT LIKE 'sess\\_subagent\\_%' ESCAPE '\\'
                    GROUP BY session_id
                    """,
                    binds: [.real(horizon * 1_000)])) ?? []
            for row in partRows {
                guard let id = row["session_id"]?.string,
                    let time = row["activity"]?.double
                else { continue }
                activity[id] = max(activity[id] ?? 0, time)
            }
            if let turnColumns = try? database.columns(in: "turn_usage"),
                Set(["session_id", "completed_at"]).isSubset(of: turnColumns)
            {
                let turnRows =
                    (try? database.query(
                        """
                        SELECT session_id, MAX(completed_at) / 1000.0 AS finished FROM turn_usage
                        WHERE completed_at > ?
                          AND session_id NOT LIKE 'sess\\_subagent\\_%' ESCAPE '\\'
                        GROUP BY session_id
                        """,
                        binds: [.real(horizon * 1_000)])) ?? []
                for row in turnRows {
                    if let id = row["session_id"]?.string,
                        !id.hasPrefix("sess_subagent_"),
                        let finished = row["finished"]?.double
                    {
                        turnFinished[id] = finished
                    }
                }
            }
        }
        result.busy = activity.sorted { $0.value > $1.value }.compactMap { id, time in
            let withinWindow = environment.now - time < TimeInterval(
                settings.busySeconds(for: "zcode"))
            // db 可用时以"活动晚于完成戳（留 5 秒落库时差容差）"判定，
            // 兜住长生成；否则退回纯窗口判定（老版本无 db.sqlite）。
            let working =
                withinWindow
                && (!usageDatabaseAvailable || time > (turnFinished[id] ?? 0) + 5)
            return working ? BusyItem(id: id, title: titles[id] ?? "(未知任务)") : nil
        }
        if result.latest == nil, let (id, time) = activity.max(by: { $0.value < $1.value }) {
            result.latest = LatestItem(title: titles[id] ?? "(未知任务)", timestamp: time)
        }
        result.activity = activity.values.max() ?? 0
        for (id, finished) in turnFinished where finished >= (activity[id] ?? 0) - 5 {
            result.activities.append(TaskActivity(
                id: "\(id):ended:\(finished)", sessionId: id, title: titles[id] ?? "(未知任务)",
                phase: "ended", updatedAt: finished))
        }
        if result.busy.isEmpty, result.activities.isEmpty, appOn, let latest = result.latest,
            transientConnections(processNames: ["ZCode"])["ZCode", default: 0] > 0
        {
            result.busy = [BusyItem(id: "conn-zcode", title: latest.title)]
        }
        return result
    }

    private func updateLatest(_ result: inout RawToolState, title: String, timestamp: TimeInterval,
                              sessionId: String? = nil)
    {
        if result.latest.map({ timestamp > $0.timestamp }) ?? true {
            result.latest = LatestItem(title: title, timestamp: timestamp, sessionId: sessionId)
        }
        result.activity = max(result.activity, timestamp)
    }

    /// lsof 全表扫描较贵（数十至数百毫秒），而它只兜底"空闲但疑似仍有
    /// 活动连接"的判定：30 秒内直接复用缓存结果。缓存落在 conn_state.json，
    /// App / SwiftBar / Übersicht 多个前端共享同一份节流。
    private static let lsofThrottleSeconds: TimeInterval = 30

    private func transientConnections(
        processNames: [String] = [], pids: [Int] = [], minimumAge: TimeInterval = 15,
        maximumAge: TimeInterval = 300
    ) -> [String: Int] {
        let cachePath = environment.path(".ai-statusbar", "conn_state.json")
        let state = files.read(cachePath).flatMap(JSONValue.object) ?? [:]
        if let computedAt = JSONValue.double(state["_lsof_at"]),
            let cached = state["_lsof_result"] as? JSONObject,
            environment.now - computedAt < Self.lsofThrottleSeconds
        {
            return cached.mapValues { JSONValue.int($0) ?? 0 }
        }
        var arguments = ["-nP", "-iTCP", "-sTCP:ESTABLISHED", "-a"]
        processNames.forEach { arguments += ["-c", $0] }
        pids.forEach { arguments += ["-p", String($0)] }
        let output = processes.output(executable: "/usr/sbin/lsof", arguments: arguments)
        var current: [String: Set<String>] = [:]
        for raw in output.split(whereSeparator: \.isNewline).dropFirst() {
            let line = String(raw)
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 9, let endpoint = parts.last, endpoint.contains("->"),
                !line.contains("->127.0.0.1"), !line.contains("->[::1]"),
                !line.contains("->localhost")
            else { continue }
            let local = endpoint.components(separatedBy: "->")[0]
            current[parts[0], default: []].insert(local.components(separatedBy: ":").last ?? local)
        }
        let old = state
        var saved: JSONObject = [:]
        var result: [String: Int] = [:]
        for (name, ports) in current {
            let previous = old[name] as? JSONObject ?? [:]
            var next: JSONObject = [:]
            var count = 0
            for port in ports {
                let first = JSONValue.double(previous[port]) ?? environment.now
                next[port] = first
                if environment.now - first >= minimumAge && environment.now - first < maximumAge {
                    count += 1
                }
            }
            saved[name] = next
            result[name] = count
        }
        saved["_lsof_at"] = environment.now
        var cachedResult: JSONObject = [:]
        for (name, count) in result { cachedResult[name] = count }
        saved["_lsof_result"] = cachedResult
        try? files.writePrivateJSON(saved, to: cachePath)
        return result
    }
}

extension String {
    fileprivate var nonempty: String? { isEmpty ? nil : self }
}
