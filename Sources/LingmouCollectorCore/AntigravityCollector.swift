import Foundation
import SQLite3

struct AntigravityCollector {
    let environment: CollectorEnvironment
    let settings: CollectorSettings
    let files: FileSupport
    let processes: ProcessSupport

    private struct Summary {
        let id: String
        let title: String
        let modified: TimeInterval
        let status: String
        let notFullyIdle: Bool
        let killed: Bool
        let parentID: String
        let nestingDepth: Int
    }

    private struct Transcript {
        let type: String
        let status: String
        let timestamp: TimeInterval
        let hasToolCalls: Bool
    }

    private enum Signal {
        case none
        case busy
        case ended(TimeInterval)
        case interrupted(TimeInterval)
    }

    private struct Group {
        var title = "(未命名会话)"
        var modified: TimeInterval = 0
        var busy = false
        var subagent = false
        var activity: TaskActivity?
    }

    func collect() -> RawToolState {
        let appOn = processes.isAppRunning(executableName: "Antigravity")
        let ideOn = processes.isAppRunning(executableName: "Antigravity IDE")
        let cliOn = processes.count(named: "agy") > 0
        let desktopOn = appOn || ideOn
        var result = RawToolState(
            processOn: desktopOn || cliOn,
            detail: desktopOn && cliOn ? "App / CLI 在线" : (desktopOn ? "App 在线" : (cliOn ? "CLI 在线" : "无进程")))
        let roots = [
            (name: "antigravity", running: appOn),
            (name: "antigravity-cli", running: cliOn),
            (name: "antigravity-ide", running: ideOn),
        ]
        var seen = Set<String>()
        for root in roots {
            let directory = environment.path(".gemini", root.name)
            guard files.manager.fileExists(atPath: directory) else { continue }
            let summaries = readSummaries(under: directory, running: root.running, result: &result)
            let ids = Set(summaries.values.keys).union(
                files.children(of: (directory as NSString).appendingPathComponent("brain")).map {
                    URL(fileURLWithPath: $0).lastPathComponent
                })
            var groups: [String: Group] = [:]
            for id in ids where seen.insert(id).inserted {
                let summary = summaries.values[id]
                let transcript = readTranscript(under: directory, id: id, result: &result)
                let groupID = rootID(for: id, summaries: summaries.values)
                let isSubagent = groupID != id || (summary?.nestingDepth ?? 0) > 0
                var group = groups[groupID] ?? Group()
                if groupID == id, isSubagent {
                    group.subagent = true
                }
                if let summary {
                    if group.modified == 0 || summary.modified > group.modified {
                        group.modified = summary.modified
                    }
                    if groupID == id, !summary.title.isEmpty {
                        group.title = summary.title
                    }
                }
                if group.title == "(未命名会话)", groupID == id {
                    group.title = title(under: directory, id: id, summary: summary)
                }
                if let transcript {
                    group.modified = max(group.modified, transcript.timestamp)
                }
                switch signal(summary: summary, transcript: transcript,
                              authoritative: summaries.authoritative, running: root.running) {
                case .none:
                    break
                case .busy:
                    group.busy = true
                case .ended(let timestamp):
                    // 子代理结束只是父会话的内部步骤，不单独或替父会话触发结束事件。
                    guard !isSubagent else { break }
                    let activity = TaskActivity(
                        id: "\(groupID):ended:\(timestamp)", sessionId: groupID,
                        title: group.title, phase: "ended", updatedAt: timestamp)
                    if activity.updatedAt > (group.activity?.updatedAt ?? 0) {
                        group.activity = activity
                    }
                case .interrupted(let timestamp):
                    guard !isSubagent else { break }
                    let activity = TaskActivity(
                        id: "\(groupID):interrupted:\(timestamp)", sessionId: groupID,
                        title: group.title, phase: "interrupted", updatedAt: timestamp)
                    if activity.updatedAt > (group.activity?.updatedAt ?? 0) {
                        group.activity = activity
                    }
                }
                groups[groupID] = group
            }
            for (id, group) in groups {
                if group.modified > 0 {
                    updateLatest(&result, title: group.title, timestamp: group.modified, sessionId: id)
                }
                if group.busy {
                    result.busy.append(BusyItem(
                        id: id, title: group.title, subagent: group.subagent ? true : nil))
                } else if let activity = group.activity {
                    result.activities.append(TaskActivity(
                        id: activity.id, sessionId: activity.sessionId, title: group.title,
                        phase: activity.phase, updatedAt: activity.updatedAt))
                }
            }
        }
        return result
    }

    /// 摘要库是 Antigravity 正在写入的 WAL 数据库。读取瞬间可能遇到文件重建、
    /// 新连接打开 WAL 或 checkpoint 的中间态：SQLite 报 CANTOPEN/IOERR/BUSY，
    /// 或看到尚无表结构的空库。这类失败按毫秒级窗口短退避重试；仍失败时使用
    /// 本机最近一次一致读取的快照，只有文件稳定后仍不兼容才报告读取异常。
    /// 不使用 immutable=1：它不读 WAL，对仍在变化的文件可能返回旧数据或错误结果。
    private static let summaryColumns = [
        "conversation_id", "title", "last_modified_time", "status", "not_fully_idle",
        "killed", "parent_conversation_id", "nesting_depth",
    ]
    static let summaryRetryDelays: [TimeInterval] = [0.05, 0.15, 0.4]
    static let summarySnapshotMaxAge: TimeInterval = 120
    static let summaryStableAge: TimeInterval = 30

    enum SummaryReadFailure: Error, Equatable {
        /// 写入过程中的瞬时不一致，可重试或使用近期快照。
        case transient(String)
        /// 已正常关闭的 WAL 库（无 -wal/-shm）：只读连接无法创建 -shm，不是写入异常。
        case closedWAL
        /// 文件稳定但表结构或数据不符合契约。
        case incompatible
    }

    private func readSummaries(
        under root: String, running: Bool, result: inout RawToolState
    ) -> (values: [String: Summary], authoritative: Bool) {
        let path = (root as NSString).appendingPathComponent("conversation_summaries.db")
        let snapshotKey = (root as NSString).lastPathComponent
        var failure: SummaryReadFailure = .transient("missing")
        attempts: for attempt in 0...Self.summaryRetryDelays.count {
            if attempt > 0 { Thread.sleep(forTimeInterval: Self.summaryRetryDelays[attempt - 1]) }
            switch readSummaryRows(path: path, running: running) {
            case .success(let rows?):
                let values = Self.summaries(from: rows)
                saveSummarySnapshot(values, key: snapshotKey)
                return (values, true)
            case .success(nil):
                // 从未有过摘要库：只依赖转写，不视为异常。近期读到过则可能正在被替换，继续重试。
                guard loadSummarySnapshot(key: snapshotKey) != nil else { return ([:], false) }
                failure = .transient("missing")
            case .failure(let error):
                failure = error
                if error == .incompatible || (error == .closedWAL && !running) { break attempts }
            }
        }
        if failure == .closedWAL {
            if let cached = loadSummarySnapshot(key: snapshotKey) { return (cached, true) }
            return ([:], false)
        }
        if case .transient = failure, let cached = loadSummarySnapshot(key: snapshotKey) {
            return (cached, true)
        }
        result.sourceError = failure == .incompatible
            ? "会话摘要数据库格式不兼容"
            : "会话摘要数据库正在写入，暂未取得一致数据"
        return ([:], false)
    }

    /// nil 表示摘要库不存在。
    private func readSummaryRows(
        path: String, running: Bool
    ) -> Result<[[String: SQLiteValue]]?, SummaryReadFailure> {
        guard files.manager.fileExists(atPath: path) else { return .success(nil) }
        do {
            let database = try SQLiteDatabase(path: path, readOnly: true)
            let rows = try database.readTransaction { database -> [[String: SQLiteValue]]? in
                let columns = try database.columns(in: "conversation_summaries")
                guard Set(Self.summaryColumns).isSubset(of: columns) else { return nil }
                return try database.query(
                    "SELECT \(Self.summaryColumns.joined(separator: ", ")) FROM conversation_summaries")
            }
            guard let rows else {
                // 表缺失或列不全：刚重建、尚未写入表结构的库也会如此，只有稳定后才算不兼容。
                return .failure(isRecentlyChanged(path) ? .transient("schema") : .incompatible)
            }
            return .success(rows)
        } catch let error as SQLiteError {
            if error.primaryCode == SQLITE_CANTOPEN,
               isClosedWALDatabase(path),
               !running || !isRecentlyChanged(path) {
                return .failure(.closedWAL)
            }
            return .failure(Self.classify(error, recentlyChanged: isRecentlyChanged(path)))
        } catch {
            return .failure(.transient(String(describing: error)))
        }
    }

    /// 检查是否为已干净关闭的 WAL 数据库：无 -wal/-shm 文件且头部的读写版本字节均为 2（WAL）。
    /// macOS 系统 SQLite 在 mode=ro 下无法为此类库创建 -shm，会直接报 SQLITE_CANTOPEN。
    private func isClosedWALDatabase(_ path: String) -> Bool {
        guard !files.manager.fileExists(atPath: path + "-wal"),
              !files.manager.fileExists(atPath: path + "-shm"),
              let handle = FileHandle(forReadingAtPath: path)
        else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 20), header.count >= 20 else { return false }
        let magic = Data("SQLite format 3\0".utf8)
        return header.prefix(16) == magic && header[18] == 2 && header[19] == 2
    }

    static func classify(_ error: SQLiteError, recentlyChanged: Bool) -> SummaryReadFailure {
        switch error.primaryCode {
        case SQLITE_BUSY, SQLITE_LOCKED, SQLITE_CANTOPEN, SQLITE_IOERR, SQLITE_PROTOCOL,
             SQLITE_SCHEMA, SQLITE_NOMEM:
            return .transient(error.description)
        default:
            // CORRUPT/NOTADB/no such table 等在文件重建窗口也会出现；文件稳定后才认定不兼容。
            return recentlyChanged ? .transient(error.description) : .incompatible
        }
    }

    private func isRecentlyChanged(_ path: String) -> Bool {
        let stamps = ["", "-wal", "-shm"].compactMap { files.modificationTime(path + $0) }
        guard let latest = stamps.max() else { return true }
        return Date().timeIntervalSince1970 - latest < Self.summaryStableAge
    }

    private static func summaries(from rows: [[String: SQLiteValue]]) -> [String: Summary] {
        var values: [String: Summary] = [:]
        for row in rows {
            guard let id = row["conversation_id"]?.string, !id.isEmpty,
                  let modified = timestamp(row["last_modified_time"]?.string)
            else { continue }
            values[id] = Summary(
                id: id, title: row["title"]?.string ?? "", modified: modified,
                status: row["status"]?.string ?? "",
                notFullyIdle: row["not_fully_idle"]?.int == 1,
                killed: row["killed"]?.int == 1,
                parentID: row["parent_conversation_id"]?.string ?? "",
                nestingDepth: row["nesting_depth"]?.int ?? 0)
        }
        return values
    }

    // MARK: - 最近一次一致读取的快照

    private var snapshotPath: String {
        environment.path(".ai-statusbar", "antigravity-summaries.json")
    }

    /// 快照只保存本机已展示的会话元数据（标题、状态、父子关系），权限 0600，不上传。
    /// 只在内容变化时落盘，避免每轮采集都重写文件。
    private func saveSummarySnapshot(_ values: [String: Summary], key: String) {
        var document = (files.read(snapshotPath).flatMap {
            try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        // 只保留近 24 小时的会话及其祖先，快照足够覆盖忙碌判断与分组，文件保持很小。
        var keep = Set(values.values.filter { environment.now - $0.modified <= 86_400 }.map(\.id))
        var frontier = Array(keep)
        while let id = frontier.popLast() {
            if let parent = values[id]?.parentID, !parent.isEmpty, values[parent] != nil,
               keep.insert(parent).inserted {
                frontier.append(parent)
            }
        }
        let rows = values.values.filter { keep.contains($0.id) }.sorted { $0.id < $1.id }
            .map { summary -> [String: Any] in
            ["id": summary.id, "title": summary.title, "modified": summary.modified,
             "status": summary.status, "not_fully_idle": summary.notFullyIdle,
             "killed": summary.killed, "parent_id": summary.parentID,
             "nesting_depth": summary.nestingDepth]
        }
        let previous = (document[key] as? [String: Any])?["rows"] as? [[String: Any]]
        let unchanged = previous.map { NSArray(array: $0).isEqual(to: rows) } ?? false
        let savedAt = ((document[key] as? [String: Any])?["saved_at"] as? Double) ?? 0
        // 内容未变时每 30 秒刷新一次时间戳即可保持快照「新鲜」。
        if unchanged, environment.now - savedAt < 30, environment.now >= savedAt { return }
        document[key] = ["saved_at": environment.now, "rows": rows]
        try? files.writePrivateJSON(document, to: snapshotPath)
    }

    private func loadSummarySnapshot(key: String) -> [String: Summary]? {
        guard let data = files.read(snapshotPath),
              let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = document[key] as? [String: Any],
              let savedAt = entry["saved_at"] as? Double,
              environment.now >= savedAt, environment.now - savedAt <= Self.summarySnapshotMaxAge,
              let rows = entry["rows"] as? [[String: Any]]
        else { return nil }
        var values: [String: Summary] = [:]
        for row in rows {
            guard let id = row["id"] as? String, !id.isEmpty,
                  let modified = row["modified"] as? Double else { continue }
            values[id] = Summary(
                id: id, title: row["title"] as? String ?? "", modified: modified,
                status: row["status"] as? String ?? "",
                notFullyIdle: row["not_fully_idle"] as? Bool ?? false,
                killed: row["killed"] as? Bool ?? false,
                parentID: row["parent_id"] as? String ?? "",
                nestingDepth: row["nesting_depth"] as? Int ?? 0)
        }
        return values
    }

    private func readTranscript(
        under root: String, id: String, result: inout RawToolState
    ) -> Transcript? {
        let path = (root as NSString).appendingPathComponent(
            "brain/\(id)/.system_generated/logs/transcript_full.jsonl")
        guard files.manager.fileExists(atPath: path) else { return nil }
        let text = files.readTail(path, bytes: 1 << 20)
        let lines = text.split(whereSeparator: \.isNewline)
        let objects = lines.compactMap { JSONValue.object(from: String($0)) }
        guard let last = objects.last else {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.sourceError = "部分会话转写格式不兼容"
            }
            return nil
        }
        if let line = lines.last, JSONValue.object(from: String(line)) == nil,
           let modified = files.modificationTime(path), environment.now - modified <= 1_800 {
            result.sourceError = "部分会话转写存在截断或格式不兼容"
        }
        guard let type = JSONValue.string(last["type"]),
              let timestamp = DateSupport.timestamp(last["created_at"])
        else { return nil }
        let calls = last["tool_calls"] as? [Any]
        return Transcript(
            type: type, status: JSONValue.string(last["status"]) ?? "",
            timestamp: timestamp, hasToolCalls: calls?.isEmpty == false)
    }

    private func signal(
        summary: Summary?, transcript: Transcript?, authoritative: Bool, running: Bool
    ) -> Signal {
        let timestamp = max(summary?.modified ?? 0, transcript?.timestamp ?? 0)
        let recent = timestamp > 0 && environment.now - timestamp <= TimeInterval(
            max(settings.busySeconds(for: "antigravity"), 1_800))
        let status = authoritative ? summary?.status ?? "" : ""
        if summary?.killed == true || status.contains("CANCEL") || status.contains("ERROR") {
            return recent ? .interrupted(timestamp) : .none
        }
        if let transcript, transcript.type == "ERROR_MESSAGE"
            || ["ERROR", "CANCELED", "CANCELLED", "INTERRUPTED"].contains(transcript.status) {
            return recent ? .interrupted(transcript.timestamp) : .none
        }
        let active = ["PENDING", "RUNNING", "WAITING"].contains(transcript?.status)
        if status.contains("RUNNING") || status.contains("PENDING") || status.contains("QUEUED")
            || summary?.notFullyIdle == true || active {
            return recent && running ? .busy : .none
        }
        guard let transcript, recent else { return .none }
        if status == "CASCADE_RUN_STATUS_IDLE" {
            if transcript.status == "DONE" && transcript.type != "USER_INPUT" {
                return .ended(transcript.timestamp)
            }
            return .none
        }
        if transcript.type == "USER_INPUT" || transcript.type == "GENERIC"
            || (transcript.type == "PLANNER_RESPONSE" && transcript.hasToolCalls)
            || active {
            return running ? .busy : .none
        }
        if transcript.type == "PLANNER_RESPONSE" || transcript.type == "FINISH",
           transcript.status == "DONE" {
            return .ended(transcript.timestamp)
        }
        return .none
    }

    private func rootID(for id: String, summaries: [String: Summary]) -> String {
        var current = id
        var visited = Set<String>()
        for _ in 0..<16 {
            guard let parent = summaries[current]?.parentID, !parent.isEmpty,
                  visited.insert(current).inserted
            else { return current }
            current = parent
        }
        return id
    }

    private func title(under root: String, id: String, summary: Summary?) -> String {
        if let title = summary?.title, !title.isEmpty { return title }
        let path = (root as NSString).appendingPathComponent("annotations/\(id).pbtxt")
        if let text = files.readText(path) {
            for line in text.split(whereSeparator: \.isNewline) {
                let value = line.trimmingCharacters(in: .whitespaces)
                guard value.hasPrefix("title:") else { continue }
                let raw = value.dropFirst("title:".count).trimmingCharacters(in: .whitespaces)
                if let object = JSONValue.object(from: "{\"value\":\(raw)}"),
                   let title = JSONValue.string(object["value"]), !title.isEmpty {
                    return title
                }
            }
        }
        return "(未命名会话)"
    }

    private func updateLatest(
        _ result: inout RawToolState, title: String, timestamp: TimeInterval, sessionId: String
    ) {
        if result.latest.map({ timestamp > $0.timestamp }) ?? true {
            result.latest = LatestItem(title: title, timestamp: timestamp, sessionId: sessionId)
        }
        result.activity = max(result.activity, timestamp)
    }

    private static func timestamp(_ value: String?) -> TimeInterval? {
        guard var value, !value.isEmpty else { return nil }
        if let space = value.firstIndex(of: " ") {
            value.replaceSubrange(space...space, with: "T")
        }
        return DateSupport.timestamp(value)
    }
}
