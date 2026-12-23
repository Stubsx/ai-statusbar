import Foundation
import SQLite3
import XCTest

@testable import LingmouCollectorCore

final class AntigravityTests: XCTestCase {
    private let now = DateSupport.timestamp("2033-05-18T03:33:20Z")!
    private let id = "12345678-1234-1234-1234-123456789abc"

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func processes(app: Bool = true, ide: Bool = false, cli: Bool = false) -> ProcessSupport {
        ProcessSupport { _, arguments, _ in
            if arguments.contains("comm=") {
                var lines: [String] = []
                if app { lines.append("/Applications/Antigravity.app/Contents/MacOS/Antigravity") }
                if ide { lines.append("/Applications/Antigravity IDE.app/Contents/MacOS/Antigravity IDE") }
                return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
            }
            return cli ? "/usr/local/bin/agy\n" : ""
        }
    }

    private func collector(
        home: URL, app: Bool = true, ide: Bool = false, cli: Bool = false
    ) -> AntigravityCollector {
        AntigravityCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processes(app: app, ide: ide, cli: cli))
    }

    private func transcript(home: URL, root: String = "antigravity", id: String? = nil) -> URL {
        home.appendingPathComponent(
            ".gemini/\(root)/brain/\(id ?? self.id)/.system_generated/logs/transcript_full.jsonl")
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func createSummaries(home: URL, root: String = "antigravity") throws -> SQLiteDatabase {
        let path = home.appendingPathComponent(".gemini/\(root)/conversation_summaries.db")
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: path.path)
        try database.execute(
            """
            CREATE TABLE conversation_summaries(
                conversation_id TEXT PRIMARY KEY, title TEXT, last_modified_time TEXT,
                status TEXT, not_fully_idle INT, killed INT, parent_conversation_id TEXT,
                nesting_depth INT)
            """)
        return database
    }

    private func addSummary(
        _ database: SQLiteDatabase, id: String, title: String, status: String,
        parentID: String = "", depth: Int = 0, notFullyIdle: Bool = false
    ) throws {
        try database.execute(
            """
            INSERT INTO conversation_summaries VALUES(?,?,?,?,0,0,?,?)
            """,
            binds: [
                .text(id), .text(title), .text("2033-05-18 03:33:20.000000000+00:00"),
                .text(status), .text(parentID), .integer(Int64(depth)),
            ])
        if notFullyIdle {
            try database.execute(
                "UPDATE conversation_summaries SET not_fully_idle=1 WHERE conversation_id=?",
                binds: [.text(id)])
        }
    }

    func testUsageParserReadsCompletedModelGeneration() throws {
        let usage = try XCTUnwrap(UsageParsers.antigravity(
            """
            {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2033-05-18T03:33:20Z","step_index":4,"model":"gemini-3-pro","input_tokens":120,"output_tokens":30,"cache_read_tokens":80}
            """, UsageParseState()))
        XCTAssertEqual(usage.timestamp, now)
        XCTAssertEqual(usage.input, 120)
        XCTAssertEqual(usage.output, 30)
        XCTAssertEqual(usage.cache, 80)
        XCTAssertEqual(usage.model, "gemini-3-pro")
        XCTAssertEqual(usage.requestID, "4")
        XCTAssertNil(UsageParsers.antigravity(
            """
            {"type":"PLANNER_RESPONSE","status":"RUNNING","created_at":"2033-05-18T03:33:20Z","input_tokens":10}
            """, UsageParseState()))
        XCTAssertNil(UsageParsers.antigravity(
            """
            {"type":"USER_INPUT","status":"DONE","created_at":"2033-05-18T03:33:20Z"}
            """, UsageParseState()))
    }

    func testRunningSummaryAndExplicitCompletion() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let database = try createSummaries(home: home)
        try addSummary(database, id: id, title: "修复适配器", status: "CASCADE_RUN_STATUS_RUNNING")
        try write(
            """
            {"type":"USER_INPUT","status":"DONE","created_at":"2033-05-18T03:33:20Z"}
            """ + "\n", to: transcript(home: home))

        var state = collector(home: home).collect()
        XCTAssertEqual(state.busy, [BusyItem(id: id, title: "修复适配器")])
        XCTAssertEqual(state.latest?.sessionId, id)

        try database.execute(
            "UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE' WHERE conversation_id=?",
            binds: [.text(id)])
        try write(
            """
            {"type":"USER_INPUT","status":"DONE","created_at":"2033-05-18T03:33:20Z"}
            {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2033-05-18T03:33:22Z","tool_calls":[]}
            """ + "\n", to: transcript(home: home))
        state = collector(home: home).collect()
        XCTAssertTrue(state.busy.isEmpty)
        XCTAssertEqual(state.activities.map(\.phase), ["ended"])

        state = collector(home: home, app: false).collect()
        XCTAssertFalse(state.processOn)
        XCTAssertTrue(state.busy.isEmpty)
        XCTAssertEqual(state.activities.map(\.phase), ["ended"])
    }

    func testActiveTranscriptAndErrorsWithoutSummaryStatus() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            """
            {"type":"GENERIC","status":"RUNNING","created_at":"2033-05-18T03:33:20Z"}
            """ + "\n", to: transcript(home: home))
        var state = collector(home: home).collect()
        XCTAssertEqual(state.busy.map(\.id), [id])

        try write(
            """
            {"type":"GENERIC","status":"DONE","created_at":"2033-05-18T03:33:20Z"}
            {"type":"ERROR_MESSAGE","status":"DONE","created_at":"2033-05-18T03:33:22Z"}
            """ + "\n", to: transcript(home: home))
        state = collector(home: home).collect()
        XCTAssertTrue(state.busy.isEmpty)
        XCTAssertEqual(state.activities.map(\.phase), ["interrupted"])
    }

    func testChildConversationIsGroupedIntoParent() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let child = "abcdefab-1234-1234-1234-123456789abc"
        let database = try createSummaries(home: home)
        try addSummary(database, id: id, title: "主任务", status: "CASCADE_RUN_STATUS_IDLE")
        try addSummary(database, id: child, title: "子代理", status: "CASCADE_RUN_STATUS_RUNNING",
                       parentID: id, depth: 1)
        try write(
            """
            {"type":"GENERIC","status":"RUNNING","created_at":"2033-05-18T03:33:20Z"}
            """ + "\n", to: transcript(home: home, id: child))
        let state = collector(home: home).collect()
        XCTAssertEqual(state.busy, [BusyItem(id: id, title: "主任务")])
        XCTAssertEqual(state.latest?.title, "主任务")
    }

    func testChildConversationCompletionDoesNotEmitEndedActivity() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let child = "abcdefab-1234-1234-1234-123456789abc"
        let database = try createSummaries(home: home)
        try addSummary(database, id: id, title: "主任务", status: "CASCADE_RUN_STATUS_IDLE")
        try addSummary(database, id: child, title: "子代理", status: "CASCADE_RUN_STATUS_IDLE",
                       parentID: id, depth: 1)
        try write(
            """
            {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2033-05-18T03:33:10Z","tool_calls":[]}
            """ + "\n", to: transcript(home: home, id: id))
        try write(
            """
            {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2033-05-18T03:33:20Z","tool_calls":[]}
            """ + "\n", to: transcript(home: home, id: child))
        let state = collector(home: home).collect()
        XCTAssertTrue(state.busy.isEmpty)
        XCTAssertEqual(state.activities.count, 1)
        XCTAssertEqual(state.activities.first?.sessionId, id)
        XCTAssertEqual(state.activities.first?.updatedAt, now - 10)
    }

    func testOrphanSubagentMarksBusyAndSuppressesEndedActivity() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let child = "abcdefab-1234-1234-1234-123456789abc"
        let database = try createSummaries(home: home)
        try addSummary(database, id: child, title: "孤立子代理", status: "CASCADE_RUN_STATUS_RUNNING",
                       parentID: "", depth: 1)
        try write(
            """
            {"type":"GENERIC","status":"RUNNING","created_at":"2033-05-18T03:33:20Z"}
            """ + "\n", to: transcript(home: home, id: child))
        var state = collector(home: home).collect()
        XCTAssertEqual(state.busy, [BusyItem(id: child, title: "孤立子代理", subagent: true)])

        try database.execute("UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE'")
        try write(
            """
            {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2033-05-18T03:33:20Z","tool_calls":[]}
            """ + "\n", to: transcript(home: home, id: child))
        state = collector(home: home).collect()
        XCTAssertTrue(state.busy.isEmpty)
        XCTAssertTrue(state.activities.isEmpty)
    }

    func testNotFullyIdleIsBusyOnlyWhileProcessRuns() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let database = try createSummaries(home: home)
        try addSummary(database, id: id, title: "待处理", status: "CASCADE_RUN_STATUS_IDLE",
                       notFullyIdle: true)
        XCTAssertEqual(collector(home: home).collect().busy.map(\.id), [id])
        XCTAssertTrue(collector(home: home, app: false).collect().busy.isEmpty)
    }

    func testUsageCollectionIsIncrementalAndDeduplicatesMirrors() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let text = """
            {"type":"USER_INPUT","status":"DONE","created_at":"2033-05-18T03:33:18Z"}
            {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2033-05-18T03:33:20Z","step_index":1,"model":"gemini-3-pro","input_tokens":120,"output_tokens":30,"cache_read_tokens":80}
            """ + "\n"
        try write(text, to: transcript(home: home))
        try write(text, to: transcript(home: home, root: "antigravity-cli"))
        for root in ["antigravity", "antigravity-cli"] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: now)],
                ofItemAtPath: transcript(home: home, root: root).path)
        }
        let environment = CollectorEnvironment(homeDirectory: home.path, now: now)
        let usageCollector = UsageCollector(environment: environment, files: FileSupport())
        XCTAssertEqual(usageCollector.antigravityUsageFiles().count, 1)
        let source = try XCTUnwrap(usageCollector.antigravityUsageFiles().first)
        let sourceText = try XCTUnwrap(FileSupport().readText(source))
        XCTAssertEqual(sourceText.split(whereSeparator: \.isNewline).compactMap {
            UsageParsers.antigravity(String($0), UsageParseState())
        }.count, 1)
        XCTAssertNotNil(FileSupport().modificationTime(source))
        var usage = usageCollector.collect()
        let daily = try SQLiteDatabase(
            path: home.appendingPathComponent(".ai-statusbar/usage.sqlite").path, readOnly: true)
        XCTAssertEqual(try daily.query("SELECT * FROM daily").count, 1)
        XCTAssertEqual(usage?.tools["antigravity"], UsageEntry(input: 120, output: 30, cache: 80))
        XCTAssertEqual(usage?.models?["gemini-3-pro"], UsageEntry(input: 120, output: 30, cache: 80))

        usage = UsageCollector(environment: environment, files: FileSupport()).collect()
        XCTAssertEqual(usage?.tools["antigravity"], UsageEntry(input: 120, output: 30, cache: 80))
    }

    private func quotaProcesses(multiple: Bool = false, environmentToken: Bool = false) -> ProcessSupport {
        let executable = "/Applications/Antigravity.app/Contents/Resources/bin/language_server"
        let serverArguments = environmentToken
            ? " --standalone --app_data_dir antigravity"
            : " --standalone --csrf_token fixture-secret --app_data_dir antigravity"
        let process = ProcessSupport { executablePath, arguments, _ in
            if executablePath == "/bin/ps" {
                if arguments.contains("eww") {
                    return environmentToken
                        ? "\(executable)\(serverArguments) ANTIGRAVITY_SERVER_CSRF_TOKEN=fixture-secret\n"
                        : ""
                }
                return "42 \(executable)\(serverArguments)\n" + (multiple ? "43 \(executable)\(serverArguments)\n" : "")
            }
            return "language_ 42 user 3u IPv4 TCP 127.0.0.1:51550 (LISTEN)\n"
        }
        process.identityOverride = { pid in
            pid == 42 || multiple && pid == 43 ? (executable, 100) : nil
        }
        return process
    }

    private func legacyQuotaStatus() -> JSONObject {
        [
            "userStatus": [
                "planName": "AI Pro",
                "cascadeModelConfigData": [
                    "clientModelConfigs": [
                        ["label": "Gemini 4 Carbon (Medium)", "quotaInfo": [
                            "remainingFraction": 0.75, "resetTime": "2033-05-18T04:33:20Z",
                        ]],
                        ["label": "Gemini 4 Carbon (High)", "quotaInfo": [
                            "remainingFraction": 0.5, "resetTime": "2033-05-18T04:33:20Z",
                        ]],
                        ["label": "Orchestrator (Argon)", "quotaInfo": [
                            "remainingFraction": 0.5, "resetTime": "2033-05-18T04:33:20Z",
                        ]],
                        ["label": "Claude Sonnet", "quotaInfo": [
                            "remainingFraction": 0.25, "resetTime": "2033-05-18T04:33:20Z",
                        ]],
                    ],
                ],
            ],
        ]
    }

    func testAntigravityQuotaFallsBackToFiveHourModelPools() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        var requested: [URLRequest] = []
        let collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(onlineQuota: true), files: FileSupport(),
            processes: quotaProcesses(),
            requestOverride: { request in
                requested.append(request)
                let path = request.url?.path ?? ""
                if path.contains("RetrieveUserQuotaSummary") {
                    return ["groups": [
                        ["displayName": "Gemini Models", "buckets": [
                            ["bucketId": "gemini-weekly", "window": "weekly", "remaining": [:]],
                        ]],
                    ]]
                }
                return self.legacyQuotaStatus()
            })
        let quota = try XCTUnwrap(collector.collect()["antigravity"] ?? nil)
        XCTAssertEqual(quota.plan, "AI Pro")
        XCTAssertEqual(quota.windows.map(\.label), ["Gemini · 5小时", "Claude + GPT · 5小时"])
        XCTAssertEqual(quota.windows.map(\.usedPercent), [50, 75])
        XCTAssertEqual(quota.windows.map(\.kind), ["5h", "5h"])
        XCTAssertEqual(quota.windows.map(\.resetsAt), [Int(now + 3_600), Int(now + 3_600)])
        XCTAssertFalse(requested.isEmpty)
        for request in requested {
            XCTAssertEqual(request.url?.host, "127.0.0.1")
            XCTAssertEqual(request.url?.port, 51_550)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-codeium-csrf-token"), "fixture-secret")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Connect-Protocol-Version"), "1")
        }
        let cache = try XCTUnwrap(FileSupport().readText(
            home.appendingPathComponent(".ai-statusbar/quota-cache.json").path))
        XCTAssertFalse(cache.contains("fixture-secret"))
    }

    func testAntigravityQuotaPrefersMeasuredSummaryWindows() throws {
        let collector = AntigravityQuotaCollector(
            environment: CollectorEnvironment(homeDirectory: NSHomeDirectory(), now: now),
            processes: quotaProcesses(),
            request: { request in
                if request.url?.path.contains("RetrieveUserQuotaSummary") == true {
                    return ["groups": [
                        ["displayName": "Gemini Models", "buckets": [
                            ["window": "weekly", "resetTime": "2033-05-25T03:33:20Z",
                             "remainingFraction": 0.4],
                            ["window": "5h", "resetTime": "2033-05-18T04:33:20Z",
                             "remaining": ["remainingFraction": 0.75]],
                        ]],
                    ]]
                }
                return self.legacyQuotaStatus()
            })
        let quota = try XCTUnwrap(collector.collect())
        XCTAssertEqual(quota.windows.count, 2)
        XCTAssertEqual(quota.windows.map(\.kind), ["week", "5h"])
        XCTAssertEqual(quota.windows.map(\.label), ["Gemini Models · 本周", "Gemini Models · 5小时"])
        XCTAssertEqual(quota.windows.map(\.usedPercent), [60, 25])
        XCTAssertEqual(quota.windows.map(\.windowMinutes), [10_080, 300])
    }

    func testAntigravityQuotaReadsCsrfTokenFromServerEnvironment() throws {
        var requested: [URLRequest] = []
        let collector = AntigravityQuotaCollector(
            environment: CollectorEnvironment(homeDirectory: NSHomeDirectory(), now: now),
            processes: quotaProcesses(environmentToken: true),
            request: { request in
                requested.append(request)
                if request.url?.path.contains("RetrieveUserQuotaSummary") == true {
                    return ["groups": [
                        ["displayName": "Gemini Models", "buckets": [
                            ["window": "weekly", "resetTime": "2033-05-25T03:33:20Z",
                             "remainingFraction": 0.856],
                        ]],
                    ]]
                }
                return self.legacyQuotaStatus()
            })
        let quota = try XCTUnwrap(collector.collect())
        XCTAssertEqual(quota.windows.map(\.usedPercent), [14.4])
        XCTAssertFalse(requested.isEmpty)
        for request in requested {
            XCTAssertEqual(request.url?.host, "127.0.0.1")
            XCTAssertEqual(request.url?.port, 51_550)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-codeium-csrf-token"), "fixture-secret")
        }
    }

    func testAntigravityQuotaFallsBackToHttpLoopbackAndNormalizesFullPastReset() throws {
        var schemes: [String] = []
        let collector = AntigravityQuotaCollector(
            environment: CollectorEnvironment(homeDirectory: NSHomeDirectory(), now: now),
            processes: quotaProcesses(environmentToken: true),
            request: { request in
                let scheme = request.url?.scheme ?? ""
                schemes.append(scheme)
                guard scheme == "http" else { return nil }
                if request.url?.path.contains("RetrieveUserQuotaSummary") == true {
                    return ["response": ["groups": [
                        ["displayName": "Gemini Models", "buckets": [
                            ["window": "weekly", "resetTime": "2033-05-25T03:33:20Z",
                             "remainingFraction": 0.921],
                            ["window": "5h", "resetTime": "2033-05-18T01:00:00Z",
                             "remainingFraction": 1.0],
                        ]],
                        ["displayName": "Claude and GPT models", "buckets": [
                            ["window": "weekly", "resetTime": "2033-05-22T03:33:20Z",
                             "remainingFraction": 0.926],
                            ["window": "5h", "remainingFraction": 1.0],
                        ]],
                    ]]]
                }
                return self.legacyQuotaStatus()
            })
        let quota = try XCTUnwrap(collector.collect())
        XCTAssertEqual(schemes, ["https", "http", "http"])
        XCTAssertEqual(quota.windows.map(\.label), [
            "Gemini Models · 本周", "Gemini Models · 5小时",
            "Claude and GPT models · 本周", "Claude and GPT models · 5小时",
        ])
        XCTAssertEqual(quota.windows.map(\.usedPercent), [7.9, 0, 7.4, 0])
        XCTAssertEqual(quota.windows[0].resetsAt, Int(DateSupport.timestamp("2033-05-25T03:33:20Z")!))
        XCTAssertEqual(quota.windows[1].resetsAt, 0, "满额但 resetTime 已过期的 5 小时窗应归一化为 0")
        XCTAssertEqual(quota.windows[3].resetsAt, 0)
    }

    func testAntigravityQuotaRejectsUnverifiedAndMultipleServers() {
        for process in [quotaProcesses(multiple: true), processes(app: false)] {
            var requestCount = 0
            let collector = AntigravityQuotaCollector(
                environment: CollectorEnvironment(homeDirectory: NSHomeDirectory(), now: now),
                processes: process,
                request: { _ in
                    requestCount += 1
                    return self.legacyQuotaStatus()
                })
            XCTAssertNil(collector.collect())
            XCTAssertEqual(requestCount, 0)
        }
    }

    func testAntigravityQuotaHonorsOfflineSettingAndCapability() {
        let collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: NSHomeDirectory(), now: now),
            settings: CollectorSettings(onlineQuota: false), files: FileSupport(),
            processes: quotaProcesses(),
            requestOverride: { _ in
                XCTFail("离线设置不应发起配额请求")
                return nil
            })
        XCTAssertNil(collector.collect()["antigravity"] ?? nil)
        XCTAssertTrue(ToolSupport.capabilities(for: "antigravity").quota)
    }

    // MARK: - 摘要库瞬时不一致

    private func summariesPath(home: URL, root: String = "antigravity") -> URL {
        home.appendingPathComponent(".gemini/\(root)/conversation_summaries.db")
    }

    /// 模拟宿主删除并重建摘要库的窗口：文件存在但尚无表结构。
    private func replaceWithEmptyDatabase(home: URL) throws {
        let path = summariesPath(home: home)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path.path + suffix)
        }
        FileManager.default.createFile(atPath: path.path, contents: Data())
    }

    func testTransientSummaryFailureUsesRecentSnapshot() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let child = "abcdefab-1234-1234-1234-123456789abc"
        do {
            let database = try createSummaries(home: home)
            try addSummary(database, id: id, title: "主任务", status: "CASCADE_RUN_STATUS_RUNNING")
            try addSummary(database, id: child, title: "子代理", status: "CASCADE_RUN_STATUS_IDLE",
                           parentID: id, depth: 1)
        }
        try write(
            """
            {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2033-05-18T03:33:20Z","tool_calls":[]}
            """ + "\n", to: transcript(home: home, id: child))
        var state = collector(home: home).collect()
        XCTAssertNil(state.sourceError)
        XCTAssertEqual(state.busy, [BusyItem(id: id, title: "主任务")])

        try replaceWithEmptyDatabase(home: home)
        state = collector(home: home).collect()
        XCTAssertNil(state.sourceError, "写入窗口内应沿用最近一次一致快照，而不是报读取异常")
        XCTAssertEqual(state.busy, [BusyItem(id: id, title: "主任务")])
        XCTAssertTrue(state.activities.isEmpty, "不能因摘要暂不可读把子会话误判为已结束")

        // 数据库暂时被移走也一样沿用快照。
        try FileManager.default.removeItem(at: summariesPath(home: home))
        state = collector(home: home).collect()
        XCTAssertNil(state.sourceError)
        XCTAssertEqual(state.busy.map(\.id), [id])
    }

    func testTransientSummaryFailureWithoutFreshSnapshotReportsWriting() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        do {
            let database = try createSummaries(home: home)
            try addSummary(database, id: id, title: "主任务", status: "CASCADE_RUN_STATUS_RUNNING")
        }
        XCTAssertNil(collector(home: home).collect().sourceError)
        try replaceWithEmptyDatabase(home: home)

        // 快照超过有效期后不再使用，避免陈旧状态长期冒充当前状态。
        let later = AntigravityCollector(
            environment: CollectorEnvironment(
                homeDirectory: home.path, now: now + AntigravityCollector.summarySnapshotMaxAge + 1),
            settings: CollectorSettings(), files: FileSupport(), processes: processes())
        let state = later.collect()
        XCTAssertEqual(state.sourceError, "会话摘要数据库正在写入，暂未取得一致数据")
        XCTAssertTrue(state.busy.isEmpty)
    }

    func testStableIncompatibleSummarySchemaReportsError() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let path = summariesPath(home: home)
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let database = try SQLiteDatabase(path: path.path)
            try database.execute("CREATE TABLE conversation_summaries(conversation_id TEXT)")
        }
        let old = Date().addingTimeInterval(-(AntigravityCollector.summaryStableAge + 30))
        for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path.path + suffix) {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: path.path + suffix)
        }
        let started = Date()
        let state = collector(home: home).collect()
        XCTAssertEqual(state.sourceError, "会话摘要数据库格式不兼容")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.3, "稳定的不兼容结构不应重试等待")
    }

    func testSummaryFailureClassification() {
        let cantOpen = SQLiteError.sqlite(code: SQLITE_CANTOPEN, message: "unable to open database file")
        XCTAssertEqual(AntigravityCollector.classify(cantOpen, recentlyChanged: false),
                       .transient("unable to open database file"))
        let busy = SQLiteError.sqlite(code: SQLITE_BUSY | (2 << 8), message: "database is locked")
        XCTAssertEqual(AntigravityCollector.classify(busy, recentlyChanged: false),
                       .transient("database is locked"))
        let missing = SQLiteError.sqlite(code: SQLITE_ERROR, message: "no such table: conversation_summaries")
        XCTAssertEqual(AntigravityCollector.classify(missing, recentlyChanged: true),
                       .transient("no such table: conversation_summaries"))
        XCTAssertEqual(AntigravityCollector.classify(missing, recentlyChanged: false), .incompatible)
        let corrupt = SQLiteError.sqlite(code: SQLITE_NOTADB, message: "file is not a database")
        XCTAssertEqual(AntigravityCollector.classify(corrupt, recentlyChanged: false), .incompatible)
    }

    func testReadOnlyURIEscapesReservedPathCharacters() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent("灵眸 #1?%x", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("a.db").path
        do {
            let database = try SQLiteDatabase(path: path)
            try database.execute("CREATE TABLE t(v)")
            try database.execute("INSERT INTO t VALUES(7)")
        }
        let reader = try SQLiteDatabase(path: path, readOnly: true)
        let rows = try reader.readTransaction { try $0.query("SELECT v FROM t") }
        XCTAssertEqual(rows.first?["v"]?.int, 7)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("灵眸 ").path))
    }

    func testClosedWALSummaryDatabaseDoesNotPoisonRunningApp() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        do {
            let appDB = try createSummaries(home: home, root: "antigravity")
            try addSummary(appDB, id: id, title: "主任务", status: "CASCADE_RUN_STATUS_RUNNING")
        }
        let cliPath = summariesPath(home: home, root: "antigravity-cli")
        do {
            let cliDB = try createSummaries(home: home, root: "antigravity-cli")
            _ = try cliDB.query("PRAGMA journal_mode=WAL")
            _ = try cliDB.query("PRAGMA wal_checkpoint(TRUNCATE)")
        }
        // 模拟 agy CLI 干净退出后 SQLite 删除 -wal/-shm，只留 WAL 头部的主库文件。
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: cliPath.path + suffix)
        }

        let started = Date()
        let state = collector(home: home, app: true, cli: false).collect()
        XCTAssertNil(state.sourceError, "未运行子目录的已关闭 WAL 库不应导致整体报读取异常")
        XCTAssertEqual(state.busy, [BusyItem(id: id, title: "主任务")])
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.3, "已关闭 WAL 库不应触发 0.6s 重试等待")
    }

    func testAntigravityIDEProcessMarksToolOnline() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let state = collector(home: home, app: false, ide: true, cli: false).collect()
        XCTAssertTrue(state.processOn)
        XCTAssertEqual(state.detail, "App 在线")
    }
}
