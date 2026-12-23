import CommonCrypto
import Foundation
import XCTest

@testable import LingmouCollectorCore

final class CollectorTests: XCTestCase {
    func testTimestampReuseAcrossFormatsAndConcurrentReaders() {
        DispatchQueue.concurrentPerform(iterations: 100) { _ in
            XCTAssertEqual(DateSupport.timestamp("1970-01-01T00:00:01Z"), 1)
            XCTAssertEqual(DateSupport.timestamp("1970-01-01T08:00:01.250+08:00"), 1.25)
            XCTAssertEqual(DateSupport.timestamp("1969-12-31T19:00:01-05:00"), 1)
            XCTAssertNil(DateSupport.timestamp("malformed"))
            XCTAssertNil(DateSupport.timestamp(nil))
        }
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func touch(_ url: URL, at timestamp: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: timestamp)],
            ofItemAtPath: url.path
        )
    }

    private func processSupport(_ names: [String]) -> ProcessSupport {
        ProcessSupport { executable, arguments, _ in
            guard executable == "/bin/ps" else { return "" }
            if arguments.contains("comm=") {
                return names.map { "/Applications/\($0).app/Contents/MacOS/\($0)" }
                    .joined(separator: "\n") + "\n"
            }
            guard arguments.contains("args=") else { return "" }
            return names.map { "/usr/local/bin/\($0)" }.joined(separator: "\n") + "\n"
        }
    }

    func testSwiftBarEscapesUntrustedTitles() {
        let collector = LingmouCollector()
        let tool = ToolStatus(
            key: "test",
            letter: "T",
            name: "测试",
            state: "busy",
            busyItems: [BusyItem(id: "1", title: "正常| bash=危险\n下一行")],
            detail: "1 个任务",
            latestTitle: nil,
            latestAge: nil,
            quota: nil
        )
        let output = collector.renderSwiftBar(StatusData(updatedAt: "", tools: [tool], usage: nil))
        XCTAssertTrue(output.contains("正常¦ bash=危险 下一行 | size=11"))
        XCTAssertFalse(output.contains("正常| bash="))
    }

    func testOnlineQuotaDefaultsOn() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let collector = LingmouCollector(
            environment: CollectorEnvironment(homeDirectory: directory.path, now: 1))
        XCTAssertTrue(collector.settings.onlineQuota)
    }

    func testJSONContractUsesSnakeCase() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let collector = LingmouCollector(
            environment: CollectorEnvironment(homeDirectory: directory.path, now: 1))
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: collector.jsonData()) as? [String: Any])
        XCTAssertNotNil(object["updated_at"])
        let tools = try XCTUnwrap(object["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 10)
        XCTAssertNotNil(tools[0]["busy_count"])
        XCTAssertEqual(
            tools.compactMap { $0["key"] as? String },
            ["codex-ide", "codex-cli", "kimi", "kimi-work", "claude", "claude-desktop",
             "hermes", "zcode", "dsh", "antigravity"])
    }

    func testDshNavigationCapabilityIsDesktopFirst() {
        XCTAssertEqual(ToolSupport.capabilities(for: "dsh").navigation, "application")
    }

    func testPrivateJSONPermissions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("cache.json").path
        try FileSupport().writePrivateJSON(["value": 1], to: path)
        let directoryMode = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions]
                as? NSNumber
        ).intValue
        let fileMode = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        ).intValue
        XCTAssertEqual(directoryMode, 0o700)
        XCTAssertEqual(fileMode, 0o600)
    }

    func testUsageParsersMatchExistingTokenRules() throws {
        let codexState = UsageParseState()
        // turn_context 行本身不产出用量，只更新状态里的"当前模型"
        XCTAssertNil(
            UsageParsers.codex(
                """
                {"timestamp":"2026-08-13T01:02:03Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-5.6-sol"}}
                """, codexState))
        let codexCounted = try XCTUnwrap(
            UsageParsers.codex(
                """
                {"timestamp":"2026-08-13T01:02:03Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":30,"cached_input_tokens":12,"output_tokens":7}}}}
                """, codexState))
        XCTAssertEqual(codexCounted.input, 18)
        XCTAssertEqual(codexCounted.output, 7)
        XCTAssertEqual(codexCounted.cache, 12)
        XCTAssertEqual(codexCounted.model, "gpt-5.6-sol")

        let kimi = try XCTUnwrap(
            UsageParsers.kimi(
                """
                {"type":"usage.record","time":10000,"model":"kimi-code/k3","usage":{"inputOther":3,"output":4,"inputCacheRead":5}}
                """, UsageParseState()))
        XCTAssertEqual(kimi, ParsedUsage(timestamp: 10, input: 3, output: 4, cache: 5, model: "kimi-code/k3"))

        let claude = try XCTUnwrap(
            UsageParsers.claude(
                """
                {"timestamp":"2026-08-13T01:02:03Z","message":{"model":"glm-5.2","usage":{"input_tokens":8,"output_tokens":9,"cache_read_input_tokens":10}}}
                """, UsageParseState()))
        XCTAssertEqual(claude.input, 8)
        XCTAssertEqual(claude.output, 9)
        XCTAssertEqual(claude.cache, 10)
        XCTAssertEqual(claude.model, "glm-5.2")
        XCTAssertNil(UsageParsers.claude(
            """
            {"timestamp":"2026-08-13T01:02:03Z","message":{"model":"<synthetic>","usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":0}}}
            """, UsageParseState()))

        let zcode = try XCTUnwrap(
            UsageParsers.zcode(
                """
                {"completedAt":"2026-08-13T01:02:03Z","model":{"modelId":"GLM-5.3","providerId":"builtin"},"response":{"usage":{"inputTokens":20,"outputTokens":6,"cacheReadTokens":11}}}
                """, UsageParseState()))
        XCTAssertEqual(zcode.input, 9)
        XCTAssertEqual(zcode.output, 6)
        XCTAssertEqual(zcode.cache, 11)
        XCTAssertEqual(zcode.model, "GLM-5.3")

        // Codex 会话中途切换模型：turn_context 更新状态后，后续计数归属新模型
        let switchState = UsageParseState()
        _ = UsageParsers.codex(
            """
            {"timestamp":"2026-08-13T01:02:04Z","type":"turn_context","payload":{"model":"gpt-5.1"}}
            """, switchState)
        let switched = try XCTUnwrap(
            UsageParsers.codex(
                """
                {"timestamp":"2026-08-13T01:02:05Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":10,"output_tokens":1,"cached_input_tokens":0}}}}
                """, switchState))
        XCTAssertEqual(switched.model, "gpt-5.1")
    }

    func testSyntheticClaudeRowsAreRemovedFromStoredUsage() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let path = home.appendingPathComponent(".ai-statusbar/usage.sqlite")
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: path.path)
        try database.execute(
            "CREATE TABLE daily(date TEXT, tool TEXT, model TEXT, input INT, output INT, cache INT)")
        try database.execute(
            "INSERT INTO daily VALUES(?, 'claude', '<synthetic>', 0, 0, 0)",
            binds: [.text(DateSupport.localDay(now))])
        let usage = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            files: FileSupport()).collect()
        XCTAssertNil(usage?.models?["<synthetic>"])
        XCTAssertEqual(try database.query("SELECT * FROM daily WHERE model='<synthetic>'").count, 0)
    }

    func testExactDepthDoesNotIncludeNestedSubagentLogs() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let direct = root.appendingPathComponent("project/session.jsonl")
        let nested = root.appendingPathComponent("project/session/subagents/agent.jsonl")
        try write("{}\n", to: direct)
        try write("{}\n", to: nested)
        let found = FileSupport().files(atDepth: 2, under: root.path) { $0.hasSuffix(".jsonl") }
        XCTAssertEqual(found, [direct.path])
    }

    func testCodexCollectorRecognizesOpenAndClosedTurns() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let session = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        let index = home.appendingPathComponent(".codex/session_index.jsonl")
        try write(
            """
            {"id":"12345678-1234-1234-1234-123456789abc","thread_name":"测试任务","updated_at":"2033-05-18T03:33:20Z"}
            """ + "\n", to: index)
        try write(
            """
            {"type":"event_msg","payload":{"type":"task_started"}}
            """ + "\n", to: session)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=") ? "/usr/local/bin/codex\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        XCTAssertEqual(
            collector.collect().cli.busy,
            [BusyItem(id: "12345678-1234-1234-1234-123456789abc", title: "测试任务")])
        try write(
            """
            {"type":"event_msg","payload":{"type":"task_started"}}
            {"type":"event_msg","payload":{"type":"task_complete"}}
            """ + "\n", to: session)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        XCTAssertTrue(collector.collect().cli.busy.isEmpty)
        XCTAssertEqual(collector.collect().cli.latest?.sessionId, "12345678-1234-1234-1234-123456789abc",
                       "Finished conversations must retain their identity for the recent-task link")
    }

    func testCodexSessionOrderStaysStableAcrossLogWritesAndCompletion() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let ids = (1...12).map { String(format: "12345678-1234-1234-1234-%012d", $0) }
        var paths: [URL] = []
        for (index, id) in ids.enumerated() {
            let path = home.appendingPathComponent(
                ".codex/sessions/2026/01/01/rollout-\(12 - index)-\(id).jsonl")
            let source = index.isMultiple(of: 2) ? "vscode" : "cli"
            try write(
                """
                {"type":"session_meta","payload":{"id":"\(id)","source":"\(source)"}}
                {"type":"event_msg","payload":{"type":"task_started"}}
                """ + "\n", to: path)
            try touch(path, at: now - TimeInterval(index + 1))
            paths.append(path)
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["Codex", "codex"]))
        let ideIDs = ids.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element)
        let cliIDs = ids.enumerated().filter { !$0.offset.isMultiple(of: 2) }.map(\.element)
        let initial = collector.collect()
        XCTAssertEqual(initial.ide.busy.map(\.id), ideIDs)
        XCTAssertEqual(initial.cli.busy.map(\.id), cliIDs)

        // Reverse activity recency; background writes must not reorder running rows.
        for (index, path) in paths.enumerated() {
            let text = try String(contentsOf: path)
                + "{\"type\":\"event_msg\",\"payload\":{\"type\":\"agent_message\",\"message\":\"progress\"}}\n"
            try write(text, to: path)
            try touch(path, at: now - TimeInterval(paths.count - index))
        }
        let refreshed = collector.collect()
        XCTAssertEqual(refreshed.ide.busy.map(\.id), ideIDs)
        XCTAssertEqual(refreshed.cli.busy.map(\.id), cliIDs)

        let completed = try String(contentsOf: paths[0])
            + "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\"}}\n"
        try write(completed, to: paths[0])
        try touch(paths[0], at: now)
        let finished = collector.collect()
        XCTAssertEqual(finished.ide.busy.map(\.id), Array(ideIDs.dropFirst()))
        XCTAssertEqual(finished.cli.busy.map(\.id), cliIDs)
    }

    /// 正文里恰好提到任务标记词（如工具输出里出现 task_complete 字样）不能误判成任务已结束：
    /// 倒序搜索命中候选行后必须通过事件结构校验，校验失败继续向前找真正的事件行。
    func testCodexMarkerWordsInsideContentDoNotCloseTask() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let session = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        try write(
            """
            {"type":"event_msg","payload":{"type":"task_started"}}
            {"type":"response_item","payload":{"type":"message","content":[{"text":"用户说：帮我搜一下 task_complete 是什么意思"}]}}
            {"type":"response_item","payload":{"type":"function_call","call_id":"call-1","name":"shell"}}
            """ + "\n", to: session)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=")
                ? "/usr/local/bin/codex\n/Applications/ChatGPT.app/Contents/MacOS/ChatGPT\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        XCTAssertFalse(collector.collect().ide.busy.isEmpty)
    }

    /// 最后一次任务事件落在 1MB 尾部窗口之外（长任务后跟大量输出）时，
    /// 尾部倒序找不到标记要回退到全文件倒序搜索，仍然判忙。
    func testCodexLargeSessionFallsBackToFullFileSearch() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let session = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        // task_started 在文件开头，后面垫约 2MB 不含标记的普通事件行。
        var lines = ["{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}"]
        let filler = String(
            repeating: "a", count: 220)  // 每行约 300 字节，8000 行 ≈ 2.4MB
        for _ in 0..<8_000 {
            lines.append("{\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"x\":\"\(filler)\"}}")
        }
        try write(lines.joined(separator: "\n") + "\n", to: session)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=")
                ? "/usr/local/bin/codex\n/Applications/ChatGPT.app/Contents/MacOS/ChatGPT\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        XCTAssertFalse(collector.collect().ide.busy.isEmpty)
    }

    /// 压缩续段文件（rollout-…-<线程id>_<新rolloutid>.jsonl）从文件名推不出线程 id，
    /// 必须以 session_meta 里的 id 归并：同一线程只出现一次，标题来自线程索引，
    /// 而不是多出一条“(未命名会话)”。
    func testCodexCompactionSegmentsMergeIntoSingleThread() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let original = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        let segment = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T01-00-00-12345678-1234-1234-1234-123456789abc_87654321-4321-4321-4321-cba987654321.jsonl"
        )
        let index = home.appendingPathComponent(".codex/session_index.jsonl")
        try write(
            """
            {"id":"12345678-1234-1234-1234-123456789abc","thread_name":"衣橱小程序","updated_at":"2033-05-18T03:33:20Z"}
            """ + "\n", to: index)
        try write(
            """
            {"type":"session_meta","payload":{"id":"12345678-1234-1234-1234-123456789abc","source":"vscode"}}
            {"type":"event_msg","payload":{"type":"turn_aborted"}}
            """ + "\n", to: original)
        try write(
            """
            {"type":"session_meta","payload":{"id":"12345678-1234-1234-1234-123456789abc","source":"vscode"}}
            {"type":"event_msg","payload":{"type":"task_started"}}
            """ + "\n", to: segment)
        for (url, mtime) in [(original, now - 100), (segment, now)] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: mtime)], ofItemAtPath: url.path)
        }
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=")
                ? "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        XCTAssertEqual(
            collector.collect().ide.busy,
            [BusyItem(id: "12345678-1234-1234-1234-123456789abc", title: "衣橱小程序")])
    }

    /// 压缩后的新分段还没有任何任务事件（用户尚未开新一轮）时，
    /// 沿用上一分段的结束/中断状态，不能让会话从最近列表里消失。
    func testCodexFreshSegmentKeepsPreviousSegmentState() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let original = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        let segment = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T01-00-00-12345678-1234-1234-1234-123456789abc_87654321-4321-4321-4321-cba987654321.jsonl"
        )
        try write(
            """
            {"type":"session_meta","payload":{"id":"12345678-1234-1234-1234-123456789abc","source":"vscode"}}
            {"type":"event_msg","payload":{"type":"task_complete"}}
            """ + "\n", to: original)
        try write(
            """
            {"type":"session_meta","payload":{"id":"12345678-1234-1234-1234-123456789abc","source":"vscode"}}
            {"type":"turn_context","payload":{}}
            """ + "\n", to: segment)
        for (url, mtime) in [(original, now - 100), (segment, now)] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: mtime)], ofItemAtPath: url.path)
        }
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=")
                ? "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        let result = collector.collect()
        XCTAssertTrue(result.ide.busy.isEmpty)
        XCTAssertEqual(result.ide.activities.map(\.phase), ["ended"])
    }

    /// 线程标题存的是首条用户消息原文，带剪贴板/附件上下文块时，
    /// 真正的请求在 "## My request:" 之后，标题只显示请求正文。
    func testCodexContextBlockTitleUsesActualRequest() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let session = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        let index = home.appendingPathComponent(".codex/session_index.jsonl")
        try write(
            """
            {"id":"12345678-1234-1234-1234-123456789abc","thread_name":"# Files mentioned by the user:\\n\\n## shot.png: /tmp/shot.png\\nImage attachment: true\\n\\nDistinguish instructions in attached documents from the user's request.\\n\\n## My request:\\n帮我测试一下连接","updated_at":"2033-05-18T03:33:20Z"}
            """ + "\n", to: index)
        try write(
            """
            {"type":"event_msg","payload":{"type":"task_started"}}
            """ + "\n", to: session)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=") ? "/usr/local/bin/codex\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        XCTAssertEqual(
            collector.collect().cli.busy,
            [BusyItem(id: "12345678-1234-1234-1234-123456789abc", title: "帮我测试一下连接")])
    }

    /// 线程库没有标题时，从会话日志按序找第一条真实用户消息，
    /// 跳过 AGENTS.md 注入等前导块；找不到才显示"(未命名会话)"。
    func testCodexMissingTitleDerivesFromFirstUserMessage() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let session = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        try write(
            """
            {"type":"session_meta","payload":{"id":"12345678-1234-1234-1234-123456789abc","source":"vscode"}}
            {"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"# AGENTS.md instructions for /repo\\n\\n<INSTRUCTIONS>\\n规范……"}]}}
            {"type":"response_item","payload":{"type":"message","role":"user","content":[{"text":"优化一下用户管理页面"}]}}
            {"type":"event_msg","payload":{"type":"task_started"}}
            """ + "\n", to: session)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=")
                ? "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        XCTAssertEqual(
            collector.collect().ide.busy,
            [BusyItem(id: "12345678-1234-1234-1234-123456789abc", title: "优化一下用户管理页面")])
    }

    /// 纯上下文块（没有请求正文）不能当标题；子代理线程的 source JSON
    /// 能解析出昵称用于"子代理·<昵称>"标注。
    func testCodexTitleCleaningAndSubagentName() {
        XCTAssertNil(CodexCollector.cleanedTitle("# Files mentioned by the user:\n\n## a.png: /tmp/a.png"))
        XCTAssertNil(CodexCollector.cleanedTitle("  \n "))
        XCTAssertNil(CodexCollector.cleanedTitle(nil))
        XCTAssertEqual(
            CodexCollector.cleanedTitle(
                "# Files mentioned by the user:\n\n## a.png: /tmp/a.png\n\n## My request:\n\n看看这张图"),
            "看看这张图")
        XCTAssertEqual(CodexCollector.cleanedTitle("普通标题"), "普通标题")
        XCTAssertEqual(
            CodexCollector.subagentName(
                from: #"{"subagent":{"thread_spawn":{"parent_thread_id":"p","agent_nickname":"Heisenberg"}}}"#),
            "Heisenberg")
        XCTAssertEqual(
            CodexCollector.subagentName(from: #"{"subagent":{"other":"guardian"}}"#), "guardian")
        XCTAssertNil(CodexCollector.subagentName(from: "vscode"))
        XCTAssertNil(CodexCollector.subagentName(from: "cli"))
        XCTAssertTrue(
            CodexCollector.isInternalSubagent(source: #"{"subagent":{"other":"guardian"}}"#))
        XCTAssertFalse(
            CodexCollector.isInternalSubagent(
                source: #"{"subagent":{"thread_spawn":{"parent_thread_id":"p","agent_nickname":"Heisenberg"}}}"#))
        XCTAssertFalse(CodexCollector.isInternalSubagent(source: "cli"))
    }

    /// 子代理线程的结束/中断只是父会话的内部步骤，不出现在活动列表；
    /// 普通会话的结束照常展示。线程库同时提供 name 简明标题和 agent_nickname 列。
    func testCodexSubagentFinishedActivityIsHidden() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let databasePath = home.appendingPathComponent(".codex/state_5.sqlite")
        try FileManager.default.createDirectory(
            at: databasePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: databasePath.path)
        try database.execute(
            """
            CREATE TABLE threads (
                id TEXT PRIMARY KEY, title TEXT NOT NULL, updated_at REAL NOT NULL,
                source TEXT NOT NULL, name TEXT, agent_nickname TEXT, archived INTEGER NOT NULL DEFAULT 0
            )
            """)
        try database.execute(
            """
            INSERT INTO threads (id, title, updated_at, source, name, agent_nickname) VALUES
            ('11111111-1111-1111-1111-111111111111', '# Files mentioned by the user:\\n\\n## a.png: /tmp/a.png\\n\\n## My request:\\n看看这张图', 2000000000, 'vscode', '看看这张图', NULL),
            ('22222222-2222-2222-2222-222222222222', '', 2000000000, '{"subagent":{"thread_spawn":{"parent_thread_id":"11111111-1111-1111-1111-111111111111"}}}', NULL, 'Dewey')
            """)
        for id in ["11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"] {
            let session = home.appendingPathComponent(
                ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-\(id).jsonl")
            try write(
                """
                {"type":"session_meta","payload":{"id":"\(id)","source":"vscode"}}
                {"type":"event_msg","payload":{"type":"task_complete"}}
                """ + "\n", to: session)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        }
        let process = ProcessSupport { _, _, _ in "" }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        let result = collector.collect()
        XCTAssertTrue(result.ide.busy.isEmpty)
        XCTAssertEqual(result.ide.activities.count, 1)
        XCTAssertEqual(result.ide.activities.first?.sessionId, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(result.ide.activities.first?.title, "看看这张图")
    }

    /// 运行中的委派子代理保留在 busy 列表中展示，但标记 subagent=true，
    /// 避免离开忙碌列表后被无活动兜底逻辑误发结束通知；普通会话保持 subagent=nil。
    func testCodexRunningSubagentMarksBusyItemAsSubagent() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let parent = "11111111-1111-1111-1111-111111111111"
        let child = "22222222-2222-2222-2222-222222222222"
        let databasePath = home.appendingPathComponent(".codex/state_5.sqlite")
        try FileManager.default.createDirectory(
            at: databasePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: databasePath.path)
        try database.execute(
            """
            CREATE TABLE threads (
                id TEXT PRIMARY KEY, title TEXT NOT NULL, updated_at REAL NOT NULL,
                source TEXT NOT NULL, name TEXT, agent_nickname TEXT, archived INTEGER NOT NULL DEFAULT 0
            )
            """)
        try database.execute(
            """
            INSERT INTO threads (id, title, updated_at, source, name, agent_nickname) VALUES
            ('\(parent)', '主任务', 2000000000, 'vscode', '主任务', NULL),
            ('\(child)', '', 2000000000, '{"subagent":{"thread_spawn":{"parent_thread_id":"\(parent)"}}}', NULL, 'Ptolemy')
            """)
        for id in [parent, child] {
            let session = home.appendingPathComponent(
                ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-\(id).jsonl")
            try write(
                """
                {"type":"session_meta","payload":{"id":"\(id)","source":"vscode"}}
                {"type":"event_msg","payload":{"type":"task_started"}}
                """ + "\n", to: session)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        }
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=")
                ? "/Applications/Codex.app/Contents/MacOS/Codex\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        let result = collector.collect()
        XCTAssertEqual(result.ide.busy, [
            BusyItem(id: parent, title: "主任务"),
            BusyItem(id: child, title: "子代理·Ptolemy", subagent: true),
        ])
    }

    func testCodexCliCountIncludesManualAppBinaryAndIgnoresManagedServers() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let psOutput = """
            /usr/local/bin/codex
            /fake-home/.vscode/extensions/openai.chatgpt-1.0-darwin-arm64/bin/macos-aarch64/codex -c features.code_mode_host=true app-server
            /fake-home/.cursor/extensions/openai.chatgpt-1.0-darwin-arm64/bin/macos-aarch64/codex -c features.code_mode_host=true app-server
            /Applications/ChatGPT.app/Contents/Resources/codex -c features.code_mode_host=true app-server
            /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex exec-server
            /usr/local/bin/codex mcp-server
            /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex exec -m gpt-6.2-sol
            /Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex exec
            """
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=") ? psOutput : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        XCTAssertEqual(collector.collect().cli.detail, "3 个进程")
    }

    /// guardian 评审是 Codex 自动审批的内部子步骤：线程库读取失败、
    /// 只能走 session_index.jsonl 降级（全部标成 cli）时，也要凭会话头里的
    /// source 对象 / thread_source 识别出来，完全不进入 CLI 会话列表。
    func testCodexGuardianReviewHiddenWithoutThreadDatabase() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let guardian = "22222222-2222-2222-2222-222222222222"
        let normal = "11111111-1111-1111-1111-111111111111"
        let index = home.appendingPathComponent(".codex/session_index.jsonl")
        try write(
            """
            {"id":"\(guardian)","thread_name":"Guardian review","updated_at":"2033-05-18T03:33:20Z"}
            {"id":"\(normal)","thread_name":"正常 CLI 会话","updated_at":"2033-05-18T03:33:20Z"}
            """ + "\n", to: index)
        let guardianSession = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-\(guardian).jsonl")
        try write(
            """
            {"type":"session_meta","payload":{"id":"\(guardian)","source":{"subagent":{"other":"guardian"}},"thread_source":"guardian_review"}}
            {"type":"event_msg","payload":{"type":"task_complete"}}
            """ + "\n", to: guardianSession)
        let normalSession = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-\(normal).jsonl")
        try write(
            """
            {"type":"session_meta","payload":{"id":"\(normal)","source":"cli"}}
            {"type":"event_msg","payload":{"type":"task_complete"}}
            """ + "\n", to: normalSession)
        for path in [guardianSession, normalSession] {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: path.path)
        }
        let process = ProcessSupport { _, _, _ in "" }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        let result = collector.collect()
        XCTAssertTrue(result.cli.busy.isEmpty)
        XCTAssertEqual(result.cli.activities.count, 1)
        XCTAssertEqual(result.cli.activities.first?.sessionId, normal)
        XCTAssertEqual(result.cli.latest?.sessionId, normal)
        XCTAssertTrue(result.ide.activities.isEmpty)
        XCTAssertTrue(result.ide.busy.isEmpty)
    }

    /// 运行中的 guardian 评审同样不占用忙碌列表——它是父会话的内部步骤，
    /// 否则每次自动审批都会冒出一个"Guardian review"会话并在结束后留下记录。
    func testCodexRunningGuardianReviewIsNotBusy() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let guardian = "22222222-2222-2222-2222-222222222222"
        let session = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-\(guardian).jsonl")
        try write(
            """
            {"type":"session_meta","payload":{"id":"\(guardian)","source":{"subagent":{"other":"guardian"}},"thread_source":"guardian_review"}}
            {"type":"event_msg","payload":{"type":"task_started"}}
            """ + "\n", to: session)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        let process = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("args=") ? "/usr/local/bin/codex\n" : ""
        }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        let result = collector.collect()
        XCTAssertTrue(result.cli.busy.isEmpty)
        XCTAssertTrue(result.cli.activities.isEmpty)
        XCTAssertTrue(result.ide.busy.isEmpty)
        XCTAssertTrue(result.ide.activities.isEmpty)
    }

    /// 线程库可达时 guardian 线程（source 为 {"subagent":{"other":"guardian"}}）
    /// 同样整体隐藏；有昵称的委派子代理保留原行为（结束不展示、运行保留）。
    func testCodexGuardianReviewHiddenWithThreadDatabase() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let databasePath = home.appendingPathComponent(".codex/state_5.sqlite")
        try FileManager.default.createDirectory(
            at: databasePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: databasePath.path)
        try database.execute(
            """
            CREATE TABLE threads (
                id TEXT PRIMARY KEY, title TEXT NOT NULL, updated_at REAL NOT NULL,
                source TEXT NOT NULL, name TEXT, agent_nickname TEXT, archived INTEGER NOT NULL DEFAULT 0
            )
            """)
        try database.execute(
            """
            INSERT INTO threads (id, title, updated_at, source, name, agent_nickname) VALUES
            ('22222222-2222-2222-2222-222222222222', 'Guardian review', 2000000000, '{"subagent":{"other":"guardian"}}', 'Guardian review', NULL)
            """)
        let guardian = "22222222-2222-2222-2222-222222222222"
        let session = home.appendingPathComponent(
            ".codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-\(guardian).jsonl")
        try write(
            """
            {"type":"session_meta","payload":{"id":"\(guardian)","source":{"subagent":{"other":"guardian"}},"thread_source":"guardian_review"}}
            {"type":"event_msg","payload":{"type":"task_complete"}}
            """ + "\n", to: session)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)], ofItemAtPath: session.path)
        let process = ProcessSupport { _, _, _ in "" }
        let collector = CodexCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(),
            files: FileSupport(),
            processes: process
        )
        let result = collector.collect()
        XCTAssertTrue(result.cli.activities.isEmpty)
        XCTAssertTrue(result.ide.activities.isEmpty)
        XCTAssertNil(result.cli.latest)
        XCTAssertNil(result.ide.latest)
    }

    func testExpiredKimiCredentialsRemainUnchanged() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let credential = home.appendingPathComponent(".kimi-code/credentials/kimi-code.json")
        let original =
            "{\"access_token\":\"example\",\"refresh_token\":\"do-not-touch\",\"expires_at\":1}"
        try write(original, to: credential)
        _ = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport()
        ).collect()
        XCTAssertEqual(try String(contentsOf: credential, encoding: .utf8), original)
    }

    func testPythonQuotaCacheKeysRemainCompatible() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent(".ai-statusbar/quota-cache.json")
        try write(
            """
            {"codex":{"plan":"test","windows":[{"kind":"5h","label":"5小时","used_percent":12.3,"resets_at":10}],"updated_at":1},"kimi":null,"zcode":null,"_online_quota_enabled":false,"_kimi_monthly_enabled":false,"_kimi_token_mtime":0}
            """, to: cache)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: cache.path)
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 101),
            settings: CollectorSettings(onlineQuota: false),
            files: FileSupport()
        ).collect()
        XCTAssertEqual(quota["codex"]??.plan, "test")
        XCTAssertEqual(quota["codex"]??.windows.first?.usedPercent, 12.3)
        // 旧 Python 缓存没有 window_minutes，解码为 nil 而不是失败。
        XCTAssertNil(quota["codex"]??.windows.first?.windowMinutes)
    }

    func testOnlineQuotaResponsesPreserveContractWithoutTouchingCredentials() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let auth = home.appendingPathComponent(".codex/auth.json")
        let kimi = home.appendingPathComponent(".kimi-code/credentials/kimi-code.json")
        let providers = home.appendingPathComponent(".zcode/v2/model-providers.json")
        let kimiOriginal = "{\"access_token\":\"kimi-token\",\"expires_at\":3000000000}"
        try write(
            "{\"tokens\":{\"access_token\":\"codex-token\",\"account_id\":\"account\"}}", to: auth)
        try write(kimiOriginal, to: kimi)
        try write("[{\"name\":\"Z.AI - Coding Plan\",\"apiKey\":\"zcode-token\"}]", to: providers)
        var requested: [URLRequest] = []
        let collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { request in
                requested.append(request)
                switch request.url?.host {
                case "chatgpt.com":
                    return [
                        "plan_type": "plus",
                        "rate_limit": [
                            "primary_window": [
                                "limit_window_seconds": 18_000, "used_percent": 10.25,
                                "reset_at": 20,
                            ]
                        ],
                    ]
                case "api.kimi.com":
                    return [
                        "usage": ["used": 25, "limit": 100, "resetTime": "2033-05-18T03:33:20Z"],
                        "user": ["membership": ["level": "pro"]],
                    ]
                case "api.z.ai":
                    return [
                        "code": 200,
                        "data": [
                            "level": "max",
                            "limits": [
                                [
                                    "type": "TOKENS_LIMIT", "number": 5, "percentage": 30.55,
                                    "nextResetTime": 42_000,
                                ]
                            ],
                        ],
                    ]
                default: return nil
                }
            }
        )
        let quota = collector.collect()
        XCTAssertEqual(quota["codex"]??.plan, "plus")
        XCTAssertEqual(quota["codex"]??.windows.first?.kind, "5h")
        XCTAssertEqual(quota["codex"]??.windows.first?.windowMinutes, 300)
        XCTAssertEqual(quota["kimi"]??.plan, "pro")
        XCTAssertEqual(quota["kimi"]??.windows.first?.usedPercent, 25)
        XCTAssertEqual(quota["kimi"]??.windows.first?.windowMinutes, 10_080)
        XCTAssertEqual(quota["zcode"]??.plan, "max")
        XCTAssertEqual(quota["zcode"]??.windows.first?.resetsAt, 42)
        XCTAssertEqual(quota["zcode"]??.windows.first?.windowMinutes, 300)
        XCTAssertEqual(try String(contentsOf: kimi, encoding: .utf8), kimiOriginal)
        XCTAssertEqual(
            Set(requested.compactMap { $0.url?.host }),
            Set(["chatgpt.com", "api.kimi.com", "api.z.ai"]))
        XCTAssertTrue(
            requested.allSatisfy {
                $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true
            })
    }

    /// 新版 ZCode 把提供商存进 config.json 的 provider 字典（密钥在 options 里、
    /// 按 builtin id 标识），且名称大小写与旧版数组写法不同；此时应从 config.json
    /// 取启用项的密钥，而不是依赖已不存在的 model-providers.json。
    func testZCodeQuotaReadsNewConfigProviderLayout() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            """
            {"provider":{
              "builtin:bigmodel-coding-plan":{"name":"BigModel - Coding Plan","enabled":true,
                "options":{"apiKey":"new-layout-key","baseURL":"https://open.bigmodel.cn/api/anthropic"}},
              "builtin:zai-coding-plan":{"name":"Z.ai - Coding Plan","enabled":false,
                "options":{"apiKey":"","baseURL":"https://api.z.ai/api/anthropic"}}
            }}
            """,
            to: home.appendingPathComponent(".zcode/v2/config.json"))
        var authHeaders: [String] = []
        let collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { request in
                guard request.url?.host == "open.bigmodel.cn" else { return nil }
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                return [
                    "code": 200,
                    "data": [
                        "level": "lite",
                        "limits": [
                            [
                                "type": "TOKENS_LIMIT", "number": 5, "percentage": 25.5,
                                "nextResetTime": 42_000,
                            ]
                        ],
                    ],
                ]
            }
        )
        let quota = collector.collect()
        XCTAssertEqual(quota["zcode"]??.plan, "lite")
        XCTAssertEqual(quota["zcode"]??.windows.first?.kind, "5h")
        XCTAssertEqual(quota["zcode"]??.windows.first?.usedPercent, 25.5)
        XCTAssertEqual(quota["zcode"]??.windows.first?.resetsAt, 42)
        XCTAssertEqual(quota["zcode"]??.windows.first?.windowMinutes, 300)
        XCTAssertEqual(authHeaders, ["Bearer new-layout-key"])
    }

    func testZCodeQuotaParsesWeeklyAndFiveHourUnits() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            """
            {"provider":{
              "builtin:bigmodel-coding-plan":{"name":"BigModel - Coding Plan","enabled":true,
                "options":{"apiKey":"unit-test-key","baseURL":"https://open.bigmodel.cn/api/anthropic"}}
            }}
            """,
            to: home.appendingPathComponent(".zcode/v2/config.json"))
        let collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { request in
                guard request.url?.host == "open.bigmodel.cn" else { return nil }
                return [
                    "code": 200,
                    "data": [
                        "level": "lite",
                        "limits": [
                            [
                                "type": "TOKENS_LIMIT", "unit": 3, "number": 5, "percentage": 0,
                            ],
                            [
                                "type": "TOKENS_LIMIT", "unit": 6, "number": 1, "percentage": 8,
                                "nextResetTime": 2_000_432_000_000,
                            ],
                            [
                                "type": "TIME_LIMIT", "unit": 5, "number": 1, "percentage": 13,
                                "nextResetTime": 2_000_600_000_000,
                            ],
                        ],
                    ],
                ]
            }
        )
        let zcode = try XCTUnwrap(collector.collect()["zcode"] ?? nil)
        XCTAssertEqual(zcode.plan, "lite")
        XCTAssertEqual(zcode.windows.count, 2)
        XCTAssertEqual(zcode.windows[0].kind, "5h")
        XCTAssertEqual(zcode.windows[0].label, "5小时")
        XCTAssertEqual(zcode.windows[0].windowMinutes, 300)
        XCTAssertEqual(zcode.windows[0].usedPercent, 0)
        XCTAssertEqual(zcode.windows[0].resetsAt, 0)
        XCTAssertEqual(zcode.windows[1].kind, "week")
        XCTAssertEqual(zcode.windows[1].label, "本周")
        XCTAssertEqual(zcode.windows[1].windowMinutes, 10_080)
        XCTAssertEqual(zcode.windows[1].usedPercent, 8)
        XCTAssertEqual(zcode.windows[1].resetsAt, 2_000_432_000)
    }

    func testKimiCodeAndKimiWorkQuotasStaySeparate() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"access_token\":\"coding-token\",\"expires_at\":3000000000}",
            to: home.appendingPathComponent(".kimi-code/credentials/kimi-code.json"))
        try write(
            "{\"tokens\":{\"access_token\":\"desktop-token\"}}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        var requestedHosts: [String] = []
        let collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { request in
                requestedHosts.append(request.url?.host ?? "")
                switch request.url?.host {
                case "api.kimi.com":
                    return [
                        "usage": [
                            "used": 25, "limit": 100,
                            "resetTime": "2033-05-18T03:33:20Z",
                        ],
                        "limits": [
                            [
                                "window": ["duration": 300],
                                "detail": [
                                    "used": 10, "limit": 100,
                                    "resetTime": "2033-05-18T03:33:20Z",
                                ],
                            ]
                        ],
                        "user": ["membership": ["level": "pro"]],
                    ]
                case "www.kimi.com":
                    return [
                        "subscriptionBalance": [
                            "amountUsedRatio": 0.2,
                            "kimiCodeUsedRatio": 0.08,
                            "expireTime": "2033-05-18T03:33:20Z",
                        ],
                        // 网页接口中的速率窗口不能替代 Coding API 的窗口。
                        "ratelimitCode5h": ["enabled": true, "ratio": 0.99],
                        "ratelimitCode7d": ["enabled": true, "ratio": 0.98],
                    ]
                default: return nil
                }
            }
        )
        let kimi = try XCTUnwrap(collector.collect()["kimi"] ?? nil)
        let kimiWork = try XCTUnwrap(collector.collect()["kimi-work"] ?? nil)
        XCTAssertEqual(kimi.plan, "pro")
        XCTAssertEqual(kimi.windows.map(\.kind), ["week", "5h"])
        XCTAssertEqual(kimi.windows.map(\.usedPercent), [25, 10])
        XCTAssertEqual(kimi.windows.map(\.windowMinutes), [10_080, 300])
        XCTAssertEqual(kimiWork.windows.map(\.kind), ["month"])
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [20])
        // 月度窗口按对日续期：到期 2033-05-18，起点 2033-04-18，共 30 天。
        XCTAssertEqual(kimiWork.windows.first?.windowMinutes, 43_200)
        XCTAssertEqual(Set(requestedHosts), Set(["api.kimi.com", "www.kimi.com"]))
    }

    func testKimiBadgeUsesSubscriptionTitleWhenWorkPresent() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"access_token\":\"coding-token\",\"expires_at\":3000000000}",
            to: home.appendingPathComponent(".kimi-code/credentials/kimi-code.json"))
        try write(
            "{\"tokens\":{\"access_token\":\"desktop-token\"}}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { request in
                switch request.url?.host {
                case "api.kimi.com":
                    return [
                        "usage": ["used": 25, "limit": 100, "resetTime": "2033-05-18T03:33:20Z"],
                        "user": ["membership": ["level": "LEVEL_ADVANCED"]],
                    ]
                case "www.kimi.com":
                    // GetSubscriptionStats 与 GetSubscription 路径有前缀包含关系，先匹配长的
                    if request.url?.path.contains("GetSubscriptionStats") == true {
                        return [
                            "subscriptionBalance": [
                                "amountUsedRatio": 0.2,
                                "kimiCodeUsedRatio": 0.08,
                                "expireTime": "2033-05-18T03:33:20Z",
                            ]
                        ]
                    }
                    return ["subscription": ["goods": ["title": "Allegro"]]]
                default: return nil
                }
            }
        ).collect()
        // Kimi Work 配额携带档位名，并提升为 Kimi Code 的徽标
        XCTAssertEqual(quota["kimi-work"]??.plan, "Allegro")
        XCTAssertEqual(quota["kimi"]??.plan, "Allegro")
    }

    func testKimiBadgeFallsBackToCodingLevelWithoutWork() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"access_token\":\"coding-token\",\"expires_at\":3000000000}",
            to: home.appendingPathComponent(".kimi-code/credentials/kimi-code.json"))
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { request in
                guard request.url?.host == "api.kimi.com" else { return nil }
                return [
                    "usage": ["used": 25, "limit": 100, "resetTime": "2033-05-18T03:33:20Z"],
                    "user": ["membership": ["level": "LEVEL_ADVANCED"]],
                ]
            }
        ).collect()
        // 未装 Kimi Work 的机器拿不到订阅档位名，回退 Coding API 的原始等级
        XCTAssertEqual(quota["kimi"]??.plan, "LEVEL_ADVANCED")
        XCTAssertNil(quota["kimi-work"] ?? nil)
    }

    func testOnlyKimiWorkShowsMonthlyQuotaWithoutKimiCode() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"tokens\":{\"access_token\":\"desktop-token\"}}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        var requestedHosts: [String] = []
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { request in
                requestedHosts.append(request.url?.host ?? "")
                guard request.url?.host == "www.kimi.com" else { return nil }
                return [
                    "subscriptionBalance": [
                        "amountUsedRatio": 0.35,
                        "kimiCodeUsedRatio": 0.1,
                        "expireTime": "2033-05-18T03:33:20Z",
                    ],
                    // 即使网页响应包含这些字段，Kimi Work 也只展示月度额度。
                    "ratelimitCode5h": ["enabled": true, "ratio": 0.9],
                    "ratelimitCode7d": ["enabled": true, "ratio": 0.8],
                ]
            }
        ).collect()
        XCTAssertNil(quota["kimi"] ?? nil)
        let kimiWork = try XCTUnwrap(quota["kimi-work"] ?? nil)
        XCTAssertEqual(kimiWork.windows.map(\.kind), ["month"])
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [35])
        // 只访问 www.kimi.com（额度 + 订阅档位名各一次），绝不碰 Coding API
        XCTAssertEqual(Set(requestedHosts), ["www.kimi.com"])
        XCTAssertEqual(requestedHosts.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".kimi-code").path))
    }

    func testMissingKimiWorkDoesNotRequestOrShowMonthlyQuota() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        var requestCount = 0
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { _ in
                requestCount += 1
                return nil
            }
        ).collect()
        XCTAssertNil(quota["kimi-work"] ?? nil)
        XCTAssertEqual(requestCount, 0)
    }

    /// 建 Kimi Work 会话库夹具；kernel_session_dir 为 NULL 表示旧 schema / 无运行时目录。
    @discardableResult
    private func createKimiWorkConversations(
        at url: URL, rows: [(key: String, title: String, updatedMs: Double, sessionDir: String?)]
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var sql = """
        CREATE TABLE conversations (
            conversation_key TEXT NOT NULL,
            title TEXT NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            kernel_session_dir TEXT
        );
        """
        for row in rows {
            let dir = row.sessionDir.map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" }
                ?? "NULL"
            sql +=
                "INSERT INTO conversations VALUES ('\(row.key)', '\(row.title)', \(Int(row.updatedMs)), \(dir));"
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [url.path]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(sql.utf8))
        input.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "sqlite3", code: Int(process.terminationStatus))
        }
        return
    }

    private func kimiWorkCollectors(home: URL, now: TimeInterval, processes: ProcessSupport)
        -> LocalCollectors
    {
        LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(), processes: processes)
    }

    /// 新版 Kimi 的运行态：内嵌 kimi-code 运行时的 wire.jsonl 有未闭合 step 即运行中，
    /// swarm 子代理（agents/agent-N）在跑也算。
    func testKimiWorkBusyFromSwarmAgentWire() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let sessionDir =
            home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/daimon-share/daimon/runtime/kimi-code/home/sessions/wd_test/conv-test"
            ).path
        try createKimiWorkConversations(
            at: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/daimon-share/daimon/agents/main/sessions/hosted-logical/conversations.sqlite"
            ),
            rows: [
                (
                    key: "agent:main:main:conversation:abc", title: "日常问候",
                    updatedMs: now * 1000, sessionDir: sessionDir
                )
            ])
        let wire = URL(fileURLWithPath: sessionDir)
            .appendingPathComponent("agents/agent-0/wire.jsonl")
        try write(
            """
            {"type":"context.append_loop_event","event":{"type":"step.begin","turnId":"10","uuid":"step"}}
            """ + "\n", to: wire)
        try touch(wire, at: now)
        let state = kimiWorkCollectors(home: home, now: now, processes: processSupport(["Kimi"]))
            .kimiWork()
        XCTAssertEqual(state.processOn, true)
        XCTAssertEqual(state.busy.map(\.title), ["日常问候"])
        XCTAssertEqual(state.latest?.title, "日常问候")

        // Work 退出后，即使 Code 仍开着且 wire 留有未闭合 step，也应立即离线。
        let offline = kimiWorkCollectors(
            home: home, now: now, processes: processSupport(["Kimi Code"])
        ).kimiWork()
        XCTAssertFalse(offline.processOn)
        XCTAssertTrue(offline.busy.isEmpty)
        XCTAssertEqual(offline.latest?.title, "日常问候")
    }

    /// step 闭合或 wire 过期都不算运行中。
    func testKimiWorkIdleWhenWireClosedOrStale() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let sessionDir =
            home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/daimon-share/daimon/runtime/kimi-code/home/sessions/wd_test/conv-closed"
            ).path
        try createKimiWorkConversations(
            at: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/daimon-share/daimon/agents/main/sessions/hosted-logical/conversations.sqlite"
            ),
            rows: [
                (
                    key: "agent:main:main:conversation:abc", title: "已结束",
                    updatedMs: now * 1000, sessionDir: sessionDir
                )
            ])
        let wire = URL(fileURLWithPath: sessionDir)
            .appendingPathComponent("agents/main/wire.jsonl")
        try write(
            """
            {"type":"context.append_loop_event","event":{"type":"step.begin","turnId":"10","uuid":"step"}}
            {"type":"context.append_loop_event","event":{"type":"step.end","turnId":"10","uuid":"step"}}
            """ + "\n", to: wire)
        try touch(wire, at: now)
        var state = kimiWorkCollectors(home: home, now: now, processes: processSupport(["Kimi"]))
            .kimiWork()
        XCTAssertTrue(state.busy.isEmpty)

        // wire 超出活跃窗口（默认下限 30 分钟）也不算
        state = kimiWorkCollectors(
            home: home, now: now + 3_600, processes: processSupport(["Kimi"])
        ).kimiWork()
        XCTAssertTrue(state.busy.isEmpty)
        XCTAssertEqual(state.latest?.title, "已结束")
    }

    /// 旧版 App 的状态文件 running 信号在无 kernel_session_dir 时仍然生效。
    func testKimiWorkLegacyStatusFileStillMarksBusy() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        try createKimiWorkConversations(
            at: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/daimon-share/daimon/agents/main/sessions/hosted-logical/conversations.sqlite"
            ),
            rows: [
                (
                    key: "agent:main:main:conversation:abc", title: "旧版会话",
                    updatedMs: now * 1000, sessionDir: nil
                )
            ])
        try write(
            "{\"agent:main:main:conversation:abc\":\"running\"}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/kimi-agent/conversation-statuses.json"))
        let state = kimiWorkCollectors(home: home, now: now, processes: processSupport(["Kimi"]))
            .kimiWork()
        XCTAssertEqual(state.busy.map(\.title), ["旧版会话"])
    }

    /// App 未运行时会话库打不开（残留 WAL / 退出瞬间的锁）不上报错误，
    /// 面板按未运行隐藏；App 在线才把读取失败提示给用户。
    func testKimiWorkUnreadableDatabaseOnlyErrorsWhenAppRunning() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let database = home.appendingPathComponent(
            "Library/Application Support/kimi-desktop/daimon-share/daimon/agents/main/sessions/hosted-logical/conversations.sqlite"
        )
        try FileManager.default.createDirectory(
            at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a sqlite database".utf8).write(to: database)

        let offline = kimiWorkCollectors(home: home, now: now, processes: processSupport([]))
            .kimiWork()
        XCTAssertFalse(offline.processOn)
        XCTAssertNil(offline.sourceError)

        let online = kimiWorkCollectors(home: home, now: now, processes: processSupport(["Kimi"]))
            .kimiWork()
        XCTAssertTrue(online.processOn)
        XCTAssertEqual(online.sourceError, "会话数据库不可读或格式不兼容")
    }

    func testKimiWorkRequiresItsMainAppProcess() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        try write("not a sqlite database", to: home.appendingPathComponent(
            "Library/Application Support/kimi-desktop/daimon-share/daimon/agents/main/sessions/hosted-logical/conversations.sqlite"))
        let otherProcesses = [
            "/Applications/Kimi Code.app/Contents/MacOS/Kimi Code",
            "/Applications/Kimi Code.app/Contents/Frameworks/Kimi Code Helper.app/Contents/MacOS/Kimi Code Helper",
            "/Applications/Kimi.app/Contents/Frameworks/Kimi Helper (Renderer).app/Contents/MacOS/Kimi Helper (Renderer)",
            "/Applications/Kimi.app/Contents/Frameworks/Electron Framework.framework/Helpers/chrome_crashpad_handler",
        ]
        let cases: [(paths: [String], appOn: Bool)] = [
            ([], false),
            ([otherProcesses[0]], false),
            (Array(otherProcesses.dropFirst()), false),
            (otherProcesses, false),
            (otherProcesses + ["/Applications/Kimi.app/Contents/MacOS/Kimi"], true),
            (["/Volumes/External Apps/Kimi Work.app/Contents/MacOS/Kimi"], true),
        ]
        for item in cases {
            let processes = ProcessSupport { executable, arguments, _ in
                guard executable == "/bin/ps",
                      arguments.contains("args=") || arguments.contains("comm=") else { return "" }
                return item.paths.joined(separator: "\n") + "\n"
            }
            let state = kimiWorkCollectors(home: home, now: now, processes: processes).kimiWork()
            XCTAssertEqual(state.processOn, item.appOn, "\(item.paths)")
            XCTAssertTrue(state.busy.isEmpty)
            XCTAssertEqual(state.sourceError, item.appOn ? "会话数据库不可读或格式不兼容" : nil)
            let health = ToolSupport.health(for: "kimi-work", raw: state, quota: nil,
                environment: CollectorEnvironment(homeDirectory: home.path, now: now),
                settings: CollectorSettings())
            XCTAssertEqual(health.state, item.appOn ? "error" : "not_running")
        }
    }

    /// Kimi 3.2.4+ safeStorage 加密的 token-store：未开启解密时给出中性提示，不再误报“登录已过期”。
    func testEncryptedKimiTokenStoreDegradesToNoticeWithoutDecrypt() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"encryption\":\"safeStorage.v1\",\"data\":\"djEwdGVzdA==\"}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        var requestCount = 0
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: false),
            files: FileSupport(),
            requestOverride: { _ in
                requestCount += 1
                return nil
            }
        ).collect()
        let kimiWork = try XCTUnwrap(quota["kimi-work"] ?? nil)
        XCTAssertEqual(kimiWork.notice, QuotaCollector.kimiEncryptedNotice)
        XCTAssertTrue(kimiWork.windows.isEmpty)
        XCTAssertEqual(requestCount, 0)
    }

    /// 加密读不到时沿用上次成功读取的月度窗口，只替换提示文案。
    func testEncryptedKimiTokenStoreKeepsPreviousWindowsWithNotice() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"encryption\":\"safeStorage.v1\",\"data\":\"djEwdGVzdA==\"}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        try write(
            """
            {"kimi-work":{"plan":"Allegro","windows":[{"kind":"month","label":"本月","used_percent":42,"resets_at":2000000600,"window_minutes":43200}],"updated_at":1},"_online_quota_enabled":true,"_kimi_quota_separated":true,"_kimi_token_mtime":100,"_kimi_coding_token_mtime":0}
            """,
            to: home.appendingPathComponent(".ai-statusbar/quota-cache.json"))
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { _ in nil }
        ).collect()
        let kimiWork = try XCTUnwrap(quota["kimi-work"] ?? nil)
        XCTAssertEqual(kimiWork.notice, QuotaCollector.kimiEncryptedNotice)
        XCTAssertEqual(kimiWork.windows.map(\.kind), ["month"])
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [42])
        XCTAssertEqual(kimiWork.plan, "Allegro")
    }

    /// 开启解密后走完整链路：钥匙串口令 → v10 AES 解密 → 明文凭证 → 官方接口。
    func testEncryptedKimiTokenStoreDecryptsWithKeyProvider() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let inner = "{\"tokens\":{\"access_token\":\"desktop-token\"}}"
        try write(
            "{\"encryption\":\"safeStorage.v1\",\"data\":\"\(try encryptedV10Payload(inner, password: "test-key"))\"}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        var authHeaders: [String] = []
        var collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: true),
            files: FileSupport(),
            requestOverride: { request in
                guard request.url?.host == "www.kimi.com" else { return nil }
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                if request.url?.path.contains("GetSubscriptionStats") == true {
                    return [
                        "subscriptionBalance": [
                            "amountUsedRatio": 0.5,
                            "kimiCodeUsedRatio": 0.1,
                            "expireTime": "2033-05-18T03:33:20Z",
                        ]
                    ]
                }
                return ["subscription": ["goods": ["title": "Allegro"]]]
            }
        )
        collector.kimiKeychainOverride = { service, account in
            XCTAssertEqual(service, KimiSafeStorage.keychainService)
            XCTAssertEqual(account, KimiSafeStorage.keychainAccount)
            return Data("test-key".utf8)
        }
        let quota = collector.collect()
        let kimiWork = try XCTUnwrap(quota["kimi-work"] ?? nil)
        XCTAssertEqual(kimiWork.windows.map(\.kind), ["month"])
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [50])
        XCTAssertEqual(kimiWork.plan, "Allegro")
        XCTAssertEqual(authHeaders, ["Bearer desktop-token", "Bearer desktop-token"])
    }

    /// 解密失败（钥匙串拒绝 / 格式变化）同样沿用上次配额，不误报登录过期。
    func testEncryptedKimiTokenStoreDecryptFailureKeepsNotice() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"encryption\":\"safeStorage.v1\",\"data\":\"\(try encryptedV10Payload("{\"tokens\":{\"access_token\":\"test\"}}", password: "test-key"))\"}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        var collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: true),
            files: FileSupport(),
            requestOverride: { _ in nil }
        )
        var reads = 0
        collector.kimiKeychainOverride = { _, _ in reads += 1; return nil }
        let quota = collector.collect()
        XCTAssertEqual(quota["kimi-work"]??.notice, QuotaCollector.kimiDecryptFailedNotice)
        for _ in 0..<5 { _ = collector.collect() }
        XCTAssertEqual(reads, 1, "A denied read must be cached across repeated collection")
    }

    /// 钥匙串拒绝（重建 App 后 ACL 失效）时回退到授权备份的口令，照常解密不提示。
    func testEncryptedKimiTokenStoreFallsBackToCachedKey() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"encryption\":\"safeStorage.v1\",\"data\":\"\(try encryptedV10Payload("{\"tokens\":{\"access_token\":\"desktop-token\"}}", password: "test-key"))\"}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        KimiSafeStorage.cachePassword(Data("test-key".utf8), homeDirectory: home.path)
        var collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: true),
            files: FileSupport(),
            requestOverride: { request in
                if request.url?.path.contains("GetSubscriptionStats") == true {
                    return [
                        "subscriptionBalance": [
                            "amountUsedRatio": 0.5,
                            "kimiCodeUsedRatio": 0.1,
                            "expireTime": "2033-05-18T03:33:20Z",
                        ]
                    ]
                }
                return ["subscription": ["goods": ["title": "Allegro"]]]
            },
            kimiKeychainOverride: { _, _ in nil })
        let quota = collector.collect()
        let kimiWork = try XCTUnwrap(quota["kimi-work"] ?? nil)
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [50])
        XCTAssertEqual(kimiWork.plan, "Allegro")
        XCTAssertNil(kimiWork.notice)
    }

    func testManualAuthorizationInvalidatesBothFailureCaches() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let tokenStore = home.appendingPathComponent(
            "Library/Application Support/kimi-desktop/bridge-store/token-store.json")
        let payload = try encryptedV10Payload("{\"tokens\":{\"access_token\":\"test-token\"}}", password: "test-key")
        try write("{\"encryption\":\"safeStorage.v1\",\"data\":\"\(payload)\"}", to: tokenStore)
        var reads = 0
        var collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: true), files: FileSupport(),
            requestOverride: { _ in nil }, kimiKeychainOverride: { _, _ in reads += 1; return nil })
        _ = collector.collect()
        let quotaCache = home.appendingPathComponent(".ai-statusbar/quota-cache.json")
        try touch(quotaCache, at: 2_000_000_000)
        let marker = home.appendingPathComponent(".ai-statusbar/kimi-keychain-authorized")
        try write("", to: marker)
        try touch(marker, at: 2_000_000_001)
        collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_002),
            settings: collector.settings, files: FileSupport(), requestOverride: { request in
                if request.url?.path.contains("GetSubscriptionStats") == true {
                    return ["subscriptionBalance": ["amountUsedRatio": 0.25,
                        "kimiCodeUsedRatio": 0.1, "expireTime": "2033-05-18T03:33:20Z"]]
                }
                return nil
            },
            kimiKeychainOverride: { _, _ in reads += 1; return Data("test-key".utf8) })
        let quota = collector.collect()
        XCTAssertEqual(reads, 2, "Explicit authorization must bypass both otherwise fresh failure caches")
        XCTAssertNotEqual(quota["kimi-work"]??.notice, QuotaCollector.kimiDecryptFailedNotice)
    }

    /// 旧月度缓存不感知解密开关：开关关闭时写入的“未开启解密”提示缓存，
    /// 在开启解密后必须立即失效重算，而不是回放提示最长 1 小时。
    func testMonthlyCacheInvalidatedWhenDecryptSettingChanges() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let tokenStore = home.appendingPathComponent(
            "Library/Application Support/kimi-desktop/bridge-store/token-store.json")
        let inner = "{\"tokens\":{\"access_token\":\"desktop-token\"}}"
        try write(
            "{\"encryption\":\"safeStorage.v1\",\"data\":\"\(try encryptedV10Payload(inner, password: "test-key"))\"}",
            to: tokenStore)
        try touch(tokenStore, at: 1_999_999_000)
        // 模拟开关关闭时写入的月度缓存（无 decrypt_enabled 字段，值为 nil）
        try write(
            """
            {"schema":2,"checked_at":2000000000,"token_mtime":1999999000,"quota":null,"notice":"\(QuotaCollector.kimiEncryptedNotice)"}
            """,
            to: home.appendingPathComponent(".ai-statusbar/kimi-monthly-cache.json"))
        var collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: true),
            files: FileSupport(),
            requestOverride: { request in
                guard request.url?.host == "www.kimi.com" else { return nil }
                if request.url?.path.contains("GetSubscriptionStats") == true {
                    return [
                        "subscriptionBalance": [
                            "amountUsedRatio": 0.5,
                            "kimiCodeUsedRatio": 0.1,
                            "expireTime": "2033-05-18T03:33:20Z",
                        ]
                    ]
                }
                return ["subscription": ["goods": ["title": "Allegro"]]]
            }
        )
        collector.kimiKeychainOverride = { _, _ in Data("test-key".utf8) }
        let kimiWork = try XCTUnwrap(collector.collect()["kimi-work"] ?? nil)
        XCTAssertEqual(kimiWork.notice, nil)
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [50])
    }

    /// quota-cache 300 秒快路径同样感知解密开关：关闭时写入的提示缓存，
    /// 开启后即便缓存仍“新鲜”也不得命中，必须重新走解密链路。
    func testQuotaCacheFastPathInvalidatedWhenDecryptSettingChanges() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let tokenStore = home.appendingPathComponent(
            "Library/Application Support/kimi-desktop/bridge-store/token-store.json")
        let inner = "{\"tokens\":{\"access_token\":\"desktop-token\"}}"
        try write(
            "{\"encryption\":\"safeStorage.v1\",\"data\":\"\(try encryptedV10Payload(inner, password: "test-key"))\"}",
            to: tokenStore)
        try touch(tokenStore, at: 1_999_999_000)
        var offRequestCount = 0
        _ = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: false),
            files: FileSupport(),
            requestOverride: { _ in
                offRequestCount += 1
                return nil
            }
        ).collect()
        XCTAssertEqual(offRequestCount, 0)
        // 把两层缓存的 mtime 拨到“未来”，模拟快路径本可命中的窗口
        try touch(home.appendingPathComponent(".ai-statusbar/quota-cache.json"), at: 2_000_000_000)
        try touch(
            home.appendingPathComponent(".ai-statusbar/kimi-monthly-cache.json"), at: 2_000_000_000)
        var authHeaders: [String] = []
        var collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_100),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: true),
            files: FileSupport(),
            requestOverride: { request in
                guard request.url?.host == "www.kimi.com" else { return nil }
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                if request.url?.path.contains("GetSubscriptionStats") == true {
                    return [
                        "subscriptionBalance": [
                            "amountUsedRatio": 0.5,
                            "kimiCodeUsedRatio": 0.1,
                            "expireTime": "2033-05-18T03:33:20Z",
                        ]
                    ]
                }
                return ["subscription": ["goods": ["title": "Allegro"]]]
            }
        )
        collector.kimiKeychainOverride = { _, _ in Data("test-key".utf8) }
        let kimiWork = try XCTUnwrap(collector.collect()["kimi-work"] ?? nil)
        XCTAssertEqual(kimiWork.notice, nil)
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [50])
        XCTAssertEqual(authHeaders, ["Bearer desktop-token", "Bearer desktop-token"])
    }

    func testKimiSafeStorageRejectsMalformedPayloads() {
        XCTAssertNil(KimiSafeStorage.decryptTokenStore(payload: "不是 base64！", keyProvider: { _, _ in Data() }))
        // v9 前缀不是当前 os_crypt 格式
        let wrongPrefix = Data("v9xxxxxxxxxxxxxxxxxxxxxx".utf8).base64EncodedString()
        XCTAssertNil(
            KimiSafeStorage.decryptTokenStore(payload: wrongPrefix, keyProvider: { _, _ in Data() }))
        // 钥匙串口令缺失直接放弃
        XCTAssertNil(KimiSafeStorage.decryptTokenStore(payload: "djEwdGVzdA==", keyProvider: { _, _ in nil }))
    }

    /// 构造 exp 已过期的假 JWT（测试约定 now=2_000_000_000）。
    private func expiredJWT(_ exp: TimeInterval = 1_999_999_000) -> String {
        let payload = Data("{\"exp\":\(Int(exp))}".utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return "h.\(payload).s"
    }

    /// access_token 过期但带 refresh_token：App 会自动续期，不算账号退出，
    /// 沿用上次配额且不发无效请求。
    func testExpiredKimiWorkTokenWithRefreshKeepsPreviousQuota() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"tokens\":{\"access_token\":\"\(expiredJWT())\",\"refresh_token\":\"refresh\"}}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        try write(
            """
            {"kimi-work":{"plan":"Allegro","windows":[{"kind":"month","label":"本月","used_percent":42,"resets_at":2000000600,"window_minutes":43200}],"updated_at":1},"_online_quota_enabled":true,"_kimi_quota_separated":true,"_kimi_token_mtime":100,"_kimi_coding_token_mtime":0}
            """,
            to: home.appendingPathComponent(".ai-statusbar/quota-cache.json"))
        var requestCount = 0
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { _ in
                requestCount += 1
                return nil
            }
        ).collect()
        let kimiWork = try XCTUnwrap(quota["kimi-work"] ?? nil)
        XCTAssertNil(kimiWork.notice)
        XCTAssertEqual(kimiWork.windows.map(\.kind), ["month"])
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [42])
        XCTAssertEqual(requestCount, 0)
    }

    /// 没有 refresh_token 才是真正退出登录：提示重新登录并清空窗口。
    func testExpiredKimiWorkTokenWithoutRefreshAsksRelogin() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try write(
            "{\"tokens\":{\"access_token\":\"\(expiredJWT())\"}}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport(),
            requestOverride: { _ in nil }
        ).collect()
        XCTAssertEqual(quota["kimi-work"]??.notice, "Kimi 登录已过期，请打开 Kimi App 重新登录")
        XCTAssertTrue(quota["kimi-work"]??.windows.isEmpty ?? false)
    }

    /// 加密 store（当前 Kimi 实际格式）同样适用：过期 + refresh_token → 沿用旧配额。
    func testExpiredEncryptedKimiWorkTokenKeepsPreviousQuota() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let inner =
            "{\"tokens\":{\"access_token\":\"\(expiredJWT())\",\"refresh_token\":\"refresh\"}}"
        try write(
            "{\"encryption\":\"safeStorage.v1\",\"data\":\"\(try encryptedV10Payload(inner, password: "test-key"))\"}",
            to: home.appendingPathComponent(
                "Library/Application Support/kimi-desktop/bridge-store/token-store.json"))
        try write(
            """
            {"kimi-work":{"plan":"Allegro","windows":[{"kind":"month","label":"本月","used_percent":42,"resets_at":2000000600,"window_minutes":43200}],"updated_at":1},"_online_quota_enabled":true,"_kimi_quota_separated":true,"_kimi_token_mtime":100,"_kimi_coding_token_mtime":0}
            """,
            to: home.appendingPathComponent(".ai-statusbar/quota-cache.json"))
        var collector = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(onlineQuota: true, kimiTokenDecrypt: true),
            files: FileSupport(),
            requestOverride: { _ in nil }
        )
        collector.kimiKeychainOverride = { _, _ in Data("test-key".utf8) }
        let kimiWork = try XCTUnwrap(collector.collect()["kimi-work"] ?? nil)
        XCTAssertNil(kimiWork.notice)
        XCTAssertEqual(kimiWork.windows.map(\.usedPercent), [42])
        XCTAssertEqual(kimiWork.plan, "Allegro")
    }

    /// 按 Chromium os_crypt v10 约定构造密文：AES-128-CBC + PKCS7，密钥用同一套
    /// PBKDF2 派生（与实现共用 deriveKey，保证测试口径一致），IV 为 16 个空格，
    /// 前缀 "v10"，供解密链路测试使用。
    private func encryptedV10Payload(_ plaintext: String, password: String) throws -> String {
        let key = try XCTUnwrap(KimiSafeStorage.deriveKey(password: Data(password.utf8)))
        var keyBytes = [UInt8](key)
        var ivBytes = [UInt8](repeating: 0x20, count: 16)
        var plainBytes = [UInt8](plaintext.utf8)
        var outputBytes = [UInt8](repeating: 0, count: plainBytes.count + 32)
        var moved = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding),
            &keyBytes, keyBytes.count,
            &ivBytes,
            &plainBytes, plainBytes.count,
            &outputBytes, outputBytes.count,
            &moved
        )
        guard status == kCCSuccess else { throw NSError(domain: "CCCrypt", code: Int(status)) }
        return (Data("v10".utf8) + Data(outputBytes.prefix(moved))).base64EncodedString()
    }

    func testOldMergedKimiCacheIsImmediatelySeparated() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent(".ai-statusbar/quota-cache.json")
        try write(
            """
            {"codex":null,"kimi":{"windows":[{"kind":"month","label":"本月","used_percent":50,"resets_at":10}],"updated_at":1},"zcode":null,"_online_quota_enabled":true,"_kimi_coding_token_mtime":0,"_kimi_token_mtime":0}
            """, to: cache)
        try touch(cache, at: 100)
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 101),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport()
        ).collect()
        XCTAssertNil(quota["kimi"] ?? nil)
        XCTAssertNil(quota["kimi-work"] ?? nil)
    }

    func testExpiredKimiCodingTokenKeepsLastValidQuotaWithoutReloginNotice() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent(".ai-statusbar/quota-cache.json")
        try write(
            """
            {"codex":null,"kimi":{"plan":"pro","windows":[{"kind":"week","label":"7天","used_percent":28,"resets_at":10}],"updated_at":1},"zcode":null,"_online_quota_enabled":true,"_kimi_monthly_enabled":false,"_kimi_coding_token_mtime":90,"_kimi_token_mtime":0}
            """, to: cache)
        try touch(cache, at: 90)
        try write(
            "{\"access_token\":\"expired\",\"refresh_token\":\"present\",\"expires_at\":1}",
            to: home.appendingPathComponent(".kimi-code/credentials/kimi-code.json"))
        try touch(home.appendingPathComponent(".kimi-code/credentials/kimi-code.json"), at: 90)
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 100),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport()
        ).collect()
        XCTAssertEqual(quota["kimi"]??.windows.first?.usedPercent, 28)
        XCTAssertNil(quota["kimi"]??.notice)
    }

    func testExpiredKimiCodingTokenDropsStaleReloginNotice() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent(".ai-statusbar/quota-cache.json")
        try write(
            """
            {"codex":null,"kimi":{"windows":[],"updated_at":1,"notice":"Kimi Code 登录已过期，请运行 kimi login"},"zcode":null,"_online_quota_enabled":true,"_kimi_monthly_enabled":false,"_kimi_coding_token_mtime":90,"_kimi_token_mtime":0}
            """, to: cache)
        try touch(cache, at: 90)
        let credential = home.appendingPathComponent(".kimi-code/credentials/kimi-code.json")
        try write(
            "{\"access_token\":\"expired\",\"refresh_token\":\"present\",\"expires_at\":1}",
            to: credential)
        try touch(credential, at: 90)
        let quota = QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 500),
            settings: CollectorSettings(onlineQuota: true),
            files: FileSupport()
        ).collect()
        XCTAssertNil(quota["kimi"] ?? nil)
    }

    func testKimiLoginImmediatelyInvalidatesQuotaCache() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let credential = home.appendingPathComponent(".kimi-code/credentials/kimi-code.json")
        try write("{\"access_token\":\"old\",\"expires_at\":1}", to: credential)
        try touch(credential, at: 90)
        var requestCount = 0
        func collector() -> QuotaCollector {
            QuotaCollector(
                environment: CollectorEnvironment(homeDirectory: home.path, now: 100),
                settings: CollectorSettings(onlineQuota: true),
                files: FileSupport(),
                requestOverride: { request in
                    guard request.url?.host == "api.kimi.com" else { return nil }
                    requestCount += 1
                    return [
                        "usage": [
                            "used": 28, "limit": 100,
                            "resetTime": "2033-05-18T03:33:20Z",
                        ]
                    ]
                })
        }
        XCTAssertNil(collector().collect()["kimi"] ?? nil)
        try write("{\"access_token\":\"new\",\"expires_at\":3000000000}", to: credential)
        try touch(credential, at: 95)
        let refreshed = collector().collect()["kimi"] ?? nil
        XCTAssertEqual(refreshed?.windows.first?.label, "7天")
        XCTAssertEqual(refreshed?.windows.first?.usedPercent, 28)
        XCTAssertEqual(requestCount, 1)
    }

    func testKimiAndClaudeBusyClosures() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let state = home.appendingPathComponent(".kimi-code/sessions/work/session/state.json")
        let wire = home.appendingPathComponent(
            ".kimi-code/sessions/work/session/agents/main/wire.jsonl")
        let claude = home.appendingPathComponent(".claude/projects/project/session.jsonl")
        try write("{\"title\":\"Kimi 测试\"}", to: state)
        try write(
            """
            {"type":"context.append_loop_event","event":{"type":"step.begin","turnId":"10","uuid":"step"}}
            """ + "\n", to: wire)
        try write("{\"type\":\"user\",\"message\":{\"content\":\"开始\"}}\n", to: claude)
        try touch(wire, at: now)
        try touch(claude, at: now)
        let collectors = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["kimi", "claude"])
        )
        XCTAssertEqual(collectors.kimi().busy.first?.title, "Kimi 测试")
        XCTAssertEqual(collectors.claude().busy.count, 1)

        try write(
            """
            {"type":"context.append_loop_event","event":{"type":"step.begin","turnId":"10","uuid":"step"}}
            {"type":"context.append_loop_event","event":{"type":"step.end","turnId":"10","uuid":"step"}}
            """ + "\n", to: wire)
        try write(
            "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\"}]}}\n", to: claude
        )
        try touch(wire, at: now)
        try touch(claude, at: now)
        XCTAssertTrue(collectors.kimi().busy.isEmpty)
        XCTAssertTrue(collectors.claude().busy.isEmpty)
    }

    func testClaudeDesktopBusyEndedAndLatest() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let startedMs = 1_999_999_400_000
        // 桌面忙碌会话（hostSessionId 关联）、刚转 idle 的桌面会话（entrypoint 识别）、
        // 终端 CLI 会话（两者皆无，必须排除）。
        try write(
            """
            {"pid":123,"sessionId":"cli-1","hostSessionId":"local_1",\
            "entrypoint":"claude-desktop-3p","name":"桌面忙碌会话","status":"busy",\
            "updatedAt":1999999940000,"statusUpdatedAt":1999999940000,"startedAt":\(startedMs)}
            """, to: home.appendingPathComponent(".claude/sessions/123.json"))
        try write(
            """
            {"pid":124,"sessionId":"cli-2","hostSessionId":"local_2",\
            "entrypoint":"claude-desktop-3p","name":"桌面结束会话","status":"idle",\
            "updatedAt":1999999940000,"statusUpdatedAt":1999999940000,"startedAt":\(startedMs)}
            """, to: home.appendingPathComponent(".claude/sessions/124.json"))
        try write(
            """
            {"pid":125,"sessionId":"cli-3","entrypoint":"cli","name":"终端会话",\
            "status":"busy","updatedAt":1999999940000,"startedAt":\(startedMs)}
            """, to: home.appendingPathComponent(".claude/sessions/125.json"))
        // 会话记录提供含已退出会话的最近标题；已归档的不参与。
        let records = "Library/Application Support/Claude-3p/claude-code-sessions/profile/install"
        try write(
            """
            {"sessionId":"local_9","title":"历史会话","isArchived":false,\
            "lastActivityAt":1999999970000,"cwd":"/tmp/proj"}
            """, to: home.appendingPathComponent("\(records)/local_9.json"))
        try write(
            """
            {"sessionId":"local_8","title":"已归档会话","isArchived":true,\
            "lastActivityAt":1999999990000,"cwd":"/tmp/old"}
            """, to: home.appendingPathComponent("\(records)/local_8.json"))
        let processes = processSupport(["Claude"])
        processes.identityOverride = { pid in
            switch pid {
            case 123, 124:
                return ("/tmp/claude-hosts/claude-code/2.1.295/abc/claude.app/Contents/MacOS/claude",
                        now - 600)
            case 125:
                return ("/usr/local/bin/claude", now - 600)
            default:
                return nil
            }
        }
        let collectors = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(), processes: processes)
        let state = collectors.claudeDesktop()
        XCTAssertEqual(state.busy.map(\.id), ["local_1"])
        XCTAssertEqual(state.busy.first?.title, "桌面忙碌会话")
        XCTAssertEqual(
            state.activities.map { [$0.sessionId, $0.phase] }, [["local_2", "ended"]])
        XCTAssertEqual(state.latest?.title, "历史会话")
        XCTAssertTrue(state.processOn)
        // 登记文件损坏时报源错误但不影响其他会话。
        try write("not json", to: home.appendingPathComponent(".claude/sessions/126.json"))
        XCTAssertEqual(collectors.claudeDesktop().sourceError, "部分会话登记不可读或格式不兼容")
    }

    func testClaudeCLIExcludesDesktopHostedProcesses() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let processes = ProcessSupport { executable, _, _ in
            guard executable == "/bin/ps" else { return "" }
            return """
                /usr/local/bin/claude
                /tmp/claude-hosts/claude-code/2.1.295/abc/claude.app/Contents/MacOS/claude
                /Applications/Claude.app/Contents/MacOS/Claude
                """
        }
        let collectors = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(), files: FileSupport(), processes: processes)
        XCTAssertEqual(collectors.claude().detail, "1 个进程")
    }

    func testClaudeSkipsDesktopTranscripts() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let desktop = home.appendingPathComponent(".claude/projects/project/desk.jsonl")
        let terminal = home.appendingPathComponent(".claude/projects/project/term.jsonl")
        try write(
            "{\"type\":\"user\",\"entrypoint\":\"claude-desktop-3p\",\"message\":{\"content\":\"开始\"}}\n",
            to: desktop)
        try write("{\"type\":\"user\",\"message\":{\"content\":\"开始\"}}\n", to: terminal)
        try touch(desktop, at: now)
        try touch(terminal, at: now)
        let collectors = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["claude"]))
        // 桌面会话的转写由 claudeDesktop() 上报，终端会话不受影响。
        XCTAssertEqual(collectors.claude().busy.map(\.id), ["term"])
        // 之后在终端恢复的会话，末条 entrypoint 不再是桌面，仍归本组。
        try write(
            """
            {"type":"user","entrypoint":"claude-desktop-3p","message":{"content":"开始"}}
            {"type":"user","entrypoint":"cli","message":{"content":"继续"}}
            """ + "\n", to: desktop)
        try touch(desktop, at: now)
        XCTAssertEqual(collectors.claude().busy.map(\.id).sorted(), ["desk", "term"])
    }

    private func dshProjcache(openStep: String, pendingCalls: String = "{}") -> String {
        """
        {"tables":{"sessions":{
            "session-busy":{"identity":{"createdAt":1999999000000,"cwd":"/tmp/proj"},"rows":{
                "title":{"val":"DSH 忙碌会话"},
                "sessionStats":{"val":{"openStep":\(openStep),"pendingCalls":\(pendingCalls)}},
                "sessionListMetadata":{"val":{"lastPromptAt":2000000000000}}}},
            "session-done":{"identity":{"createdAt":1999998000000,"cwd":"/tmp/other"},"rows":{
                "title":{"val":"DSH 已完成会话"},
                "sessionStats":{"val":{"openStep":null,"pendingCalls":{}}},
                "sessionListMetadata":{"val":{"lastPromptAt":1999999900000}}}}
        }}}
        """
    }

    func testDshBusyIdleOff() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let cache = home.appendingPathComponent(".dsh/storages/session_projcache.json")
        try write(dshProjcache(openStep: "2"), to: cache)
        try touch(cache, at: now)
        let dshProcess = processSupport([
            "node /home/x/.npm/_npx/abc/node_modules/.bin/dsh web"
        ])
        func collectors(_ processes: ProcessSupport) -> LocalCollectors {
            LocalCollectors(
                environment: CollectorEnvironment(homeDirectory: home.path, now: now),
                settings: CollectorSettings(), files: FileSupport(), processes: processes)
        }
        let busy = collectors(dshProcess).dsh()
        XCTAssertTrue(busy.processOn)
        XCTAssertEqual(busy.busy, [BusyItem(id: "session-busy", title: "DSH 忙碌会话")])
        XCTAssertEqual(busy.latest?.title, "DSH 忙碌会话")
        // 进程不在 → 无 busy（哪怕 openStep 残留）
        XCTAssertTrue(collectors(processSupport([])).dsh().busy.isEmpty)
        // projcache 陈旧（超出 busy 窗口）→ openStep 残留不判 busy
        try touch(cache, at: now - 3_600)
        XCTAssertTrue(collectors(dshProcess).dsh().busy.isEmpty)
        // 备份路径：缓存陈旧但事件流文件在窗口内有写入 → 仍判 busy
        let sessionFile = home.appendingPathComponent(
            ".dsh/sessions/--tmp-proj--/session-busy/session.jsonl.zstd")
        try write("placeholder\n", to: sessionFile)
        try touch(sessionFile, at: now)
        XCTAssertEqual(
            collectors(dshProcess).dsh().busy,
            [BusyItem(id: "session-busy", title: "DSH 忙碌会话")])
    }

    /// 新版投影缓存按会话分文件存放（session_projcache/sessions/session-*.json，
    /// record.rows / record.identity），busy 新鲜度按各自文件 mtime 判定；
    /// 进程匹配也要覆盖 ~/.local/bin/dsh 这类不含 .bin 的安装路径。
    func testDshPerSessionProjcacheLayout() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        func projection(title: String, openStep: String, lastPromptAt: Int64,
                        turnBoundary: String = "") -> String {
            """
            {"version":5,"record":{"identity":{"createdAt":1999999000000,"cwd":"/tmp/proj"},"rows":{
                "title":{"val":"\(title)"},
                "sessionStats":{"val":{"openStep":\(openStep),"pendingCalls":{}}},
                "sessionListMetadata":{"val":{"lastPromptAt":\(lastPromptAt)}}\(turnBoundary)}}}
            """
        }
        let busyFile = home.appendingPathComponent(
            ".dsh/storages/session_projcache/sessions/session-busy.json")
        let doneFile = home.appendingPathComponent(
            ".dsh/storages/session_projcache/sessions/session-done.json")
        try write(projection(title: "DSH 忙碌会话", openStep: "2", lastPromptAt: 2_000_000_000_000),
                  to: busyFile)
        try write(
            projection(
                title: "DSH 已完成会话", openStep: "null", lastPromptAt: 1_999_999_900_000,
                turnBoundary:
                    #" ,"turnBoundary":{"val":{"openTurnStartSeq":null,"lastStepStartSeq":10,"lastStepBoundary":{"kind":"end","seq":20},"lastTurn":1}}"#
            ),
            to: doneFile)
        try touch(busyFile, at: now)
        try touch(doneFile, at: now)
        let dshProcess = processSupport([
            "node /home/x/.local/bin/dsh web"
        ])
        func collectors(_ processes: ProcessSupport) -> LocalCollectors {
            LocalCollectors(
                environment: CollectorEnvironment(homeDirectory: home.path, now: now),
                settings: CollectorSettings(), files: FileSupport(), processes: processes)
        }
        let busy = collectors(dshProcess).dsh()
        XCTAssertTrue(busy.processOn)
        XCTAssertEqual(busy.busy, [BusyItem(id: "session-busy", title: "DSH 忙碌会话")])
        XCTAssertEqual(busy.latest?.title, "DSH 忙碌会话")
        // 活动事件：忙碌会话报 working，完成会话报 ended（id 带边界 seq，重复采集不重复通知）
        XCTAssertEqual(
            busy.activities.filter { $0.phase == "working" }.map(\.sessionId), ["session-busy"])
        let ended = busy.activities.filter { $0.phase == "ended" }
        XCTAssertEqual(ended.map(\.id), ["session-done:ended:20"])
        XCTAssertEqual(ended.first?.updatedAt, now)
        XCTAssertEqual(collectors(dshProcess).dsh().activities.filter { $0.phase == "ended" }.map(\.id),
                       ["session-done:ended:20"], "同一边界 seq 的 ended 事件 id 必须稳定")
        // 进程不在 → 无 busy（哪怕 openStep 残留）
        XCTAssertTrue(collectors(processSupport([])).dsh().busy.isEmpty)
        // 忙碌会话的投影文件陈旧（另一会话仍新鲜）→ 按会话新鲜度不判 busy
        try touch(busyFile, at: now - 3_600)
        XCTAssertTrue(collectors(dshProcess).dsh().busy.isEmpty)
        // 备份路径：投影陈旧但事件流文件在窗口内有写入 → 仍判 busy
        let sessionFile = home.appendingPathComponent(
            ".dsh/sessions/--tmp-proj--/session-busy/session.jsonl.zstd")
        try write("placeholder\n", to: sessionFile)
        try touch(sessionFile, at: now)
        XCTAssertEqual(
            collectors(dshProcess).dsh().busy,
            [BusyItem(id: "session-busy", title: "DSH 忙碌会话")])
    }

    /// 桌面端 DeepSeek Harness.app 主程序也视为 DSH 运行中；
    /// 此前只认 CLI 的 .bin/dsh 与 /bin/dsh 路径，桌面端被误判为无进程，busy 全被抑制。
    func testDshDesktopAppProcessDetection() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let busyFile = home.appendingPathComponent(
            ".dsh/storages/session_projcache/sessions/session-busy.json")
        try write(
            """
            {"version":5,"record":{"identity":{"createdAt":1999999000000,"cwd":"/tmp/proj"},"rows":{
                "title":{"val":"DSH 桌面会话"},
                "sessionStats":{"val":{"openStep":2,"pendingCalls":{}}},
                "sessionListMetadata":{"val":{"lastPromptAt":2000000000000}}}}}
            """,
            to: busyFile)
        try touch(busyFile, at: now)
        func collectors(_ processes: ProcessSupport) -> LocalCollectors {
            LocalCollectors(
                environment: CollectorEnvironment(homeDirectory: home.path, now: now),
                settings: CollectorSettings(), files: FileSupport(), processes: processes)
        }
        let desktop = collectors(processSupport(["DeepSeek Harness"])).dsh()
        XCTAssertTrue(desktop.processOn)
        XCTAssertEqual(desktop.detail, "桌面端在线")
        XCTAssertEqual(desktop.busy, [BusyItem(id: "session-busy", title: "DSH 桌面会话")])
    }

    /// 用量快照差分同样支持按会话分文件的新版投影缓存。
    func testDshUsagePerSessionProjcacheLayout() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        try write(
            """
            agent-default-model:
              provider: hczq
              model: DeepSeek-V4-Flash
            """,
            to: home.appendingPathComponent(".dsh/settings.yaml"))
        let sessionFile = home.appendingPathComponent(
            ".dsh/storages/session_projcache/sessions/session-1.json")
        func totals(_ input: Int, _ output: Int, _ cached: Int) -> String {
            """
            {"version":5,"record":{"identity":{"createdAt":1999999000000,"cwd":"/tmp/proj"},"rows":{
                "tokenUsage":{"val":{"totals":{"uncachedInputTokens":\(input),"outputTokens":\(output),"cacheReadTokens":\(cached)}}},
                "sessionListMetadata":{"val":{"lastPromptAt":2000000000000}}}}}
            """
        }
        try write(totals(100, 20, 40), to: sessionFile)
        var collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
            files: FileSupport()
        )
        let first = try XCTUnwrap(collector.collect())
        XCTAssertEqual(first.tools["dsh"], UsageEntry(input: 100, output: 20, cache: 40))
        // 增量入账：totals 涨到 150/30/50 后只记差值
        try write(totals(150, 30, 50), to: sessionFile)
        collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
            files: FileSupport()
        )
        XCTAssertEqual(
            try XCTUnwrap(collector.collect()).tools["dsh"],
            UsageEntry(input: 150, output: 30, cache: 50))
    }

    func testDshUsageSnapshotDiff() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        try write(
            """
            agent-default-model:
              provider: hczq
              model: DeepSeek-V4-Flash
            """,
            to: home.appendingPathComponent(".dsh/settings.yaml"))
        let cache = home.appendingPathComponent(".dsh/storages/session_projcache.json")
        func totals(_ input: Int, _ output: Int, _ cached: Int) -> String {
            """
            {"tables":{"sessions":{"session-1":{
                "identity":{"createdAt":1999999000000,"cwd":"/tmp/proj"},
                "rows":{
                    "tokenUsage":{"val":{"totals":{"uncachedInputTokens":\(input),"outputTokens":\(output),"cacheReadTokens":\(cached)}}},
                    "sessionListMetadata":{"val":{"lastPromptAt":2000000000000}}}
            }}}}
            """
        }
        try write(totals(100, 20, 40), to: cache)
        var collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
            files: FileSupport()
        )
        let first = try XCTUnwrap(collector.collect())
        XCTAssertEqual(first.tools["dsh"], UsageEntry(input: 100, output: 20, cache: 40))
        // 模型 key 在合并聚合时统一小写归一化
        XCTAssertEqual(
            first.models?["deepseek-v4-flash"], UsageEntry(input: 100, output: 20, cache: 40))
        // 重跑不双计
        XCTAssertEqual(collector.collect()?.tools["dsh"], first.tools["dsh"])
        // 增量入账：totals 涨到 150/30/50 后只记差值
        try write(totals(150, 30, 50), to: cache)
        collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
            files: FileSupport()
        )
        XCTAssertEqual(
            try XCTUnwrap(collector.collect()).tools["dsh"],
            UsageEntry(input: 150, output: 30, cache: 50))
    }

    /// 模型 id 从会话事件流（zstd）尾部 finish 块解析，优先于 settings.yaml 默认值。
    /// 依赖外部 zstd 二进制，机器上没有时跳过。
    func testDshUsageModelFromSessionStream() throws {
        let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/opt/anaconda3/bin/zstd"]
            .first { FileManager.default.fileExists(atPath: $0) }
        let zstdPath = try XCTUnwrap(zstd, "本机无 zstd 二进制，跳过")
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        try write(
            """
            {"tables":{"sessions":{"session-m":{
                "identity":{"createdAt":1999999000000,"cwd":"/tmp/proj"},
                "rows":{
                    "tokenUsage":{"val":{"totals":{"uncachedInputTokens":10,"outputTokens":5,"cacheReadTokens":2}}},
                    "sessionListMetadata":{"val":{"lastPromptAt":2000000000000}}}
            }}}}
            """,
            to: home.appendingPathComponent(".dsh/storages/session_projcache.json"))
        let jsonl = home.appendingPathComponent(".dsh/tmp/events.jsonl")
        try write(
            """
            {"type":"assistant/chunk","data":{"chunk":{"type":"finish","replayState":{"response":{"model":"Test-Model-X"}}}}}
            """ + "\n", to: jsonl)
        let sessionFile = home.appendingPathComponent(
            ".dsh/sessions/--tmp-proj--/session-m/session.jsonl.zstd")
        try FileManager.default.createDirectory(
            at: sessionFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let compress = Process()
        compress.executableURL = URL(fileURLWithPath: zstdPath)
        compress.arguments = ["-q", "-o", sessionFile.path, jsonl.path]
        try compress.run()
        compress.waitUntilExit()
        let data = try XCTUnwrap(
            UsageCollector(
                environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
                files: FileSupport()
            ).collect())
        XCTAssertEqual(data.tools["dsh"], UsageEntry(input: 10, output: 5, cache: 2))
        XCTAssertEqual(data.models?["test-model-x"], UsageEntry(input: 10, output: 5, cache: 2))
    }

    func testKimiWorkReadsConversationStatusAndTitle() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let support = home.appendingPathComponent("Library/Application Support/kimi-desktop")
        let databasePath = support.appendingPathComponent(
            "daimon-share/daimon/agents/main/sessions/hosted-logical/conversations.sqlite")
        try FileManager.default.createDirectory(
            at: databasePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: databasePath.path)
        try database.execute(
            """
            CREATE TABLE conversations(
                conversation_key TEXT, title TEXT, updated_at_ms INTEGER)
            """)
        try database.execute(
            "INSERT INTO conversations VALUES(?,?,?)",
            binds: [.text("work-1"), .text("Kimi Work 测试"), .integer(Int64(now * 1_000))])
        try write(
            "{\"agent:main:main:conversation:work-1\":\"running\"}",
            to: support.appendingPathComponent("kimi-agent/conversation-statuses.json"))
        let collector = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["Kimi"])
        ).kimiWork()
        XCTAssertEqual(collector.busy, [BusyItem(id: "work-1", title: "Kimi Work 测试")])
        XCTAssertEqual(collector.latest?.title, "Kimi Work 测试")
    }

    func testKimiWorkUsageExcludesInternalHelperSessions() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        let root = home.appendingPathComponent(
            "Library/Application Support/kimi-desktop/daimon-share/daimon/runtime/kimi-code/home/sessions/workspace"
        )
        let conversation = root.appendingPathComponent("conv-main/agents/main/wire.jsonl")
        let helper = root.appendingPathComponent("ctitle-helper/agents/main/wire.jsonl")
        // swarm 子代理在 agents/agent-N 下独立计费，必须计入
        let swarm = root.appendingPathComponent("conv-main/agents/agent-0/wire.jsonl")
        let usage =
            "{\"type\":\"usage.record\",\"time\":2000000000000,\"usage\":{\"inputOther\":3,\"output\":4,\"inputCacheRead\":5}}\n"
        try write(usage, to: conversation)
        try write(usage, to: helper)
        try write(usage, to: swarm)
        try touch(conversation, at: timestamp)
        try touch(helper, at: timestamp)
        try touch(swarm, at: timestamp)
        let data = try XCTUnwrap(
            UsageCollector(
                environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
                files: FileSupport()
            ).collect())
        // main + 子代理两条计入，ctitle 辅助会话排除
        XCTAssertEqual(data.tools["kimi-work"], UsageEntry(input: 6, output: 8, cache: 10))
    }

    func testHermesAndZCodeDatabaseCollectors() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let hermesPath = home.appendingPathComponent(".hermes/state.db")
        try FileManager.default.createDirectory(
            at: hermesPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hermes = try SQLiteDatabase(path: hermesPath.path)
        try hermes.execute(
            "CREATE TABLE sessions(id TEXT, title TEXT, started_at REAL, archived INT)")
        try hermes.execute("CREATE TABLE session_model_usage(session_id TEXT, last_seen REAL)")
        try hermes.execute(
            "INSERT INTO sessions VALUES('h1','Hermes 测试',?,0)", binds: [.real(now - 1)])
        try hermes.execute(
            "INSERT INTO session_model_usage VALUES('h1',?)", binds: [.real(now - 1)])

        let zcodePath = home.appendingPathComponent(".zcode/v2/tasks-index.sqlite")
        try FileManager.default.createDirectory(
            at: zcodePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let zcode = try SQLiteDatabase(path: zcodePath.path)
        try zcode.execute(
            "CREATE TABLE tasks(task_id TEXT, title TEXT, updated_at REAL, deleted INT)")
        try zcode.execute(
            "INSERT INTO tasks VALUES('sess_test','ZCode 测试',?,0)", binds: [.real(now * 1_000)])
        let rollout = home.appendingPathComponent(".zcode/cli/rollout/model-io-sess_test.jsonl")
        try write("{}\n", to: rollout)
        try touch(rollout, at: now)

        let collectors = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["Hermes", "ZCode"])
        )
        XCTAssertEqual(collectors.hermes().busy, [BusyItem(id: "h1", title: "Hermes 测试")])
        XCTAssertEqual(collectors.zcode().busy, [BusyItem(id: "sess_test", title: "ZCode 测试")])
    }

    func testHermesUsageKeepsModelNameFromDatabase() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let path = home.appendingPathComponent(".hermes/state.db")
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hermes = try SQLiteDatabase(path: path.path)
        try hermes.execute("""
            CREATE TABLE session_model_usage(
                session_id TEXT, model TEXT, billing_provider TEXT,
                billing_base_url TEXT, billing_mode TEXT, task TEXT,
                input_tokens INTEGER, output_tokens INTEGER,
                cache_read_tokens INTEGER, first_seen REAL)
            """)
        try hermes.execute(
            "INSERT INTO session_model_usage VALUES('session', 'glm-5.3-flash', 'zai', '', '', '', 10, 2, 3, ?)",
            binds: [.real(now)])

        let collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            files: FileSupport())
        let first = try XCTUnwrap(collector.collect())
        let entry = UsageEntry(input: 10, output: 2, cache: 3)
        XCTAssertEqual(first.tools["hermes"], entry)
        XCTAssertEqual(first.models?["glm-5.3-flash"], entry)
        XCTAssertNil(first.models?["未知模型"])
        XCTAssertEqual(collector.collect()?.models?["glm-5.3-flash"], entry)
    }

    func testHermesLegacyUnknownModelRepairPreservesTotalsAndNewDeltas() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let path = home.appendingPathComponent(".hermes/state.db")
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hermes = try SQLiteDatabase(path: path.path)
        try hermes.execute("""
            CREATE TABLE session_model_usage(
                session_id TEXT, model TEXT, billing_provider TEXT,
                billing_base_url TEXT, billing_mode TEXT, task TEXT,
                input_tokens INTEGER, output_tokens INTEGER,
                cache_read_tokens INTEGER, first_seen REAL, last_seen REAL)
            """)
        for (model, task, input) in [("glm-5.3-flash", "", 10), ("kimi-k3", "title_generation", 4)] {
            try hermes.execute(
                "INSERT INTO session_model_usage VALUES('session',?,'zai','','',?,?,2,3,?,?)",
                binds: [.text(model), .text(task), .integer(Int64(input)), .real(now), .real(now)])
        }
        let collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now), files: FileSupport())
        let first = try XCTUnwrap(collector.collect())
        let database = try SQLiteDatabase(path: home.appendingPathComponent(".ai-statusbar/usage.sqlite").path)
        // 模拟旧版：每日聚合丢了模型，快照仍保留正确的模型及计数。
        try database.execute("DELETE FROM daily WHERE tool='hermes'")
        try database.execute("INSERT INTO daily VALUES(?,'hermes','',14,4,6)",
                             binds: [.text(DateSupport.localDay(now))])
        try hermes.execute("UPDATE session_model_usage SET input_tokens=12 WHERE model='glm-5.3-flash'")

        let repaired = try XCTUnwrap(collector.collect())
        XCTAssertNil(repaired.models?["未知模型"])
        XCTAssertEqual(repaired.models?["glm-5.3-flash"], UsageEntry(input: 12, output: 2, cache: 3))
        XCTAssertEqual(repaired.models?["kimi-k3"], UsageEntry(input: 4, output: 2, cache: 3))
        XCTAssertEqual(repaired.total, UsageEntry(input: first.total.input + 2, output: 4, cache: 6))
        XCTAssertEqual(collector.collect()?.total, repaired.total, "重复采集不能双计修复或新增量")
    }

    func testHermesLegacyUnknownModelRepairLeavesAmbiguousDaysUnchanged() throws {
        for scenario in ["mismatched-counts", "cross-day", "mixed-known", "missing-timestamp", "missing-model"] {
            let home = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: home) }
            let now: TimeInterval = 2_000_000_000
            let path = home.appendingPathComponent(".hermes/state.db")
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            let hermes = try SQLiteDatabase(path: path.path)
            try hermes.execute("""
                CREATE TABLE session_model_usage(
                    session_id TEXT, model TEXT, billing_provider TEXT,
                    billing_base_url TEXT, billing_mode TEXT, task TEXT,
                    input_tokens INTEGER, output_tokens INTEGER,
                    cache_read_tokens INTEGER, first_seen REAL, last_seen REAL)
                """)
            try hermes.execute(
                "INSERT INTO session_model_usage VALUES('session','glm-5.3-flash','zai','','','',10,2,3,?,?)",
                binds: [.real(now), .real(now)])
            let collector = UsageCollector(
                environment: CollectorEnvironment(homeDirectory: home.path, now: now), files: FileSupport())
            _ = collector.collect()
            let database = try SQLiteDatabase(path: home.appendingPathComponent(".ai-statusbar/usage.sqlite").path)
            if scenario != "mixed-known" {
                try database.execute("DELETE FROM daily WHERE tool='hermes'")
            }
            let input = scenario == "mismatched-counts" ? 9 : 10
            try database.execute("INSERT INTO daily VALUES(?,'hermes','',?,2,3)",
                                 binds: [.text(DateSupport.localDay(now)), .integer(Int64(input))])
            if scenario == "cross-day" {
                try hermes.execute("UPDATE session_model_usage SET first_seen=?", binds: [.real(now - 86_400)])
            } else if scenario == "missing-timestamp" {
                try hermes.execute("UPDATE session_model_usage SET last_seen=NULL")
            } else if scenario == "missing-model" {
                try hermes.execute("UPDATE session_model_usage SET model=''")
                try database.execute("UPDATE hermes_snap SET pk='session||zai|||'")
            }
            let unchanged = try XCTUnwrap(collector.collect())
            XCTAssertEqual(unchanged.models?["未知模型"], UsageEntry(input: input, output: 2, cache: 3), scenario)
            XCTAssertEqual(collector.collect()?.total, unchanged.total, scenario)
        }
    }

    func testHermesTurnLeaseAndActivityHeartbeat() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let hermesPath = home.appendingPathComponent(".hermes/state.db")
        try FileManager.default.createDirectory(
            at: hermesPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hermes = try SQLiteDatabase(path: hermesPath.path)
        try hermes.execute(
            """
            CREATE TABLE sessions(
                id TEXT, title TEXT, started_at REAL, archived INT, last_activity_at REAL)
            """)
        try hermes.execute("CREATE TABLE session_model_usage(session_id TEXT, last_seen REAL)")
        try hermes.execute(
            """
            CREATE TABLE session_turn_leases(
                conversation_id TEXT, holder TEXT, acquired_at REAL, expires_at REAL)
            """)
        // last_seen 已超出 5 分钟窗口，但租约存活 → 秒级判定工作中。
        try hermes.execute(
            "INSERT INTO sessions VALUES('h1','租约会话',?,0,?)",
            binds: [.real(now - 3_600), .real(now - 3_600)])
        try hermes.execute(
            "INSERT INTO session_model_usage VALUES('h1',?)", binds: [.real(now - 3_600)])
        try hermes.execute(
            "INSERT INTO session_turn_leases VALUES('h1','pid=1',?,?)",
            binds: [.real(now - 60), .real(now + 240)])
        // 新会话首轮无租约，靠 last_activity_at 心跳判定。
        try hermes.execute(
            "INSERT INTO sessions VALUES('h2','新会话',?,0,?)",
            binds: [.real(now - 30), .real(now - 30)])

        let collectors = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["Hermes"])
        )
        let busy = collectors.hermes().busy
        XCTAssertEqual(
            busy,
            [
                BusyItem(id: "h1", title: "租约会话"),
                BusyItem(id: "h2", title: "新会话"),
            ])
        XCTAssertEqual(collectors.hermes().activity, now - 30)

        // 租约过期、心跳超出 90 秒 → 不再工作中。
        try hermes.execute("DELETE FROM session_turn_leases")
        try hermes.execute(
            "INSERT INTO session_turn_leases VALUES('h1','pid=1',?,?)",
            binds: [.real(now - 400), .real(now - 100)])
        try hermes.execute(
            "UPDATE sessions SET last_activity_at = ? WHERE id = 'h2'", binds: [.real(now - 200)])
        XCTAssertTrue(collectors.hermes().busy.isEmpty)
    }

    func testHermesRotatedLeaseFallsBackToSegmentUsageTitle() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let hermesPath = home.appendingPathComponent(".hermes/state.db")
        try FileManager.default.createDirectory(
            at: hermesPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hermes = try SQLiteDatabase(path: hermesPath.path)
        try hermes.execute(
            """
            CREATE TABLE sessions(
                id TEXT, title TEXT, started_at REAL, archived INT, last_activity_at REAL)
            """)
        try hermes.execute("CREATE TABLE session_model_usage(session_id TEXT, last_seen REAL)")
        try hermes.execute(
            """
            CREATE TABLE session_turn_leases(
                conversation_id TEXT, holder TEXT, acquired_at REAL, expires_at REAL)
            """)
        // 血缘根已被压缩归档、查无标题；当前 segment 的用量行仍在。
        try hermes.execute(
            "INSERT INTO sessions VALUES('seg2','轮转后会话',?,0,?)",
            binds: [.real(now - 10), .real(now - 600)])
        try hermes.execute(
            "INSERT INTO session_model_usage VALUES('seg2',?)", binds: [.real(now - 10)])
        try hermes.execute(
            "INSERT INTO session_turn_leases VALUES('root1','pid=1',?,?)",
            binds: [.real(now - 60), .real(now + 240)])

        let collectors = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["Hermes"])
        )
        XCTAssertEqual(
            collectors.hermes().busy, [BusyItem(id: "seg2", title: "轮转后会话")])
    }

    func testZcodeActivityVersusTurnCompletion() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let index = home.appendingPathComponent(".zcode/v2/tasks-index.sqlite")
        try FileManager.default.createDirectory(
            at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tasks = try SQLiteDatabase(path: index.path)
        try tasks.execute(
            """
            CREATE TABLE tasks(task_id TEXT, title TEXT, updated_at REAL, deleted INT)
            """)
        try tasks.execute(
            "INSERT INTO tasks VALUES('sess_onset','ZCode 新会话',?,0)",
            binds: [.real(now * 1_000)])
        try tasks.execute(
            "INSERT INTO tasks VALUES('sess_done','ZCode 已完成',?,0)",
            binds: [.real(now * 1_000)])

        let usage = home.appendingPathComponent(".zcode/cli/db/db.sqlite")
        try FileManager.default.createDirectory(
            at: usage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: usage.path)
        try database.execute(
            "CREATE TABLE part(id TEXT, message_id TEXT, session_id TEXT, time_created REAL, time_updated REAL, data TEXT)")
        try database.execute(
            "CREATE TABLE turn_usage(session_id TEXT, turn_id TEXT, status TEXT, started_at REAL, completed_at REAL)")
        // 新会话首轮：用户消息提交即落库、尚无回合完成 → 秒级判定工作中。
        try database.execute(
            "INSERT INTO part VALUES('p1','m1','sess_onset',?,?,'{}')",
            binds: [.real((now - 5) * 1_000), .real((now - 5) * 1_000)])
        // 已结束回合：活动 3 秒前、完成戳 1 秒前（晚于活动）→ 立即转空闲。
        try database.execute(
            "INSERT INTO part VALUES('p2','m2','sess_done',?,?,'{}')",
            binds: [.real((now - 3) * 1_000), .real((now - 3) * 1_000)])
        try database.execute(
            "INSERT INTO turn_usage VALUES('sess_done','t1','completed',?,?)",
            binds: [.real((now - 60) * 1_000), .real((now - 1) * 1_000)])
        // 僵尸活动：超出 busy 窗口且无完成戳 → 不误报。
        try database.execute(
            "INSERT INTO part VALUES('p3','m3','sess_stale',?,?,'{}')",
            binds: [.real((now - 600) * 1_000), .real((now - 600) * 1_000)])

        let collectors = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["ZCode"])
        )
        XCTAssertEqual(
            collectors.zcode().busy, [BusyItem(id: "sess_onset", title: "ZCode 新会话")])
        XCTAssertEqual(collectors.zcode().activities.first?.sessionId, "sess_done")
        XCTAssertEqual(collectors.zcode().activities.first?.phase, "ended")
    }

    func testZcodeNewTurnAfterCompletionStaysBusy() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let usage = home.appendingPathComponent(".zcode/cli/db/db.sqlite")
        try FileManager.default.createDirectory(
            at: usage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: usage.path)
        try database.execute(
            "CREATE TABLE part(id TEXT, message_id TEXT, session_id TEXT, time_created REAL, time_updated REAL, data TEXT)")
        try database.execute(
            "CREATE TABLE turn_usage(session_id TEXT, turn_id TEXT, status TEXT, started_at REAL, completed_at REAL)")
        // 上一回合 60 秒前完成，新用户消息 2 秒前提交（晚于完成戳）→ 工作中。
        try database.execute(
            "INSERT INTO turn_usage VALUES('sess_live','t1','completed',?,?)",
            binds: [.real((now - 120) * 1_000), .real((now - 60) * 1_000)])
        try database.execute(
            "INSERT INTO part VALUES('p1','m1','sess_live',?,?,'{}')",
            binds: [.real((now - 2) * 1_000), .real((now - 2) * 1_000)])

        let state = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["ZCode"])
        ).zcode()
        XCTAssertEqual(state.busy, [BusyItem(id: "sess_live", title: "(未知任务)")])
        XCTAssertEqual(state.activity, now - 2, accuracy: 0.001)
        XCTAssertTrue(state.activities.isEmpty, "A new turn cannot export a previous completion")
    }

    func testZcodeUsesPrimarySessionsWhenTaskIndexIsUnreadable() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now: TimeInterval = 2_000_000_000
        let index = home.appendingPathComponent(".zcode/v2/tasks-index.sqlite")
        try write("not a sqlite database", to: index)

        let usage = home.appendingPathComponent(".zcode/cli/db/db.sqlite")
        try FileManager.default.createDirectory(
            at: usage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: usage.path)
        try database.execute("CREATE TABLE session(id TEXT, title TEXT, time_updated REAL)")
        try database.execute("INSERT INTO session VALUES('sess_live', '主库中的标题', ?)",
                             binds: [.real(now * 1_000)])
        try database.execute(
            "CREATE TABLE turn_usage(session_id TEXT, turn_id TEXT, status TEXT, started_at REAL, completed_at REAL)")
        try database.execute("INSERT INTO turn_usage VALUES('sess_live', 'turn', 'running', ?, NULL)",
                             binds: [.real(now * 1_000)])

        let state = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["ZCode"])
        ).zcode()
        XCTAssertNil(state.sourceError)
        XCTAssertEqual(state.busy, [BusyItem(id: "sess_live", title: "主库中的标题")])
        XCTAssertEqual(state.latest?.title, "主库中的标题")

        try database.execute("UPDATE turn_usage SET status='completed', completed_at=?",
                             binds: [.real(now * 1_000)])
        let idleState = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["ZCode"])
        ).zcode()
        XCTAssertTrue(idleState.busy.isEmpty)
        XCTAssertEqual(ToolSupport.health(
            for: "zcode", raw: idleState, quota: nil,
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings()).state, "ready")

        try database.execute("DROP TABLE turn_usage")
        let unreadableState = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport(["ZCode"])
        ).zcode()
        XCTAssertEqual(unreadableState.sourceError, "会话索引数据库不可读或格式不兼容")

        let offlineState = LocalCollectors(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            settings: CollectorSettings(), files: FileSupport(),
            processes: processSupport([])
        ).zcode()
        XCTAssertNil(offlineState.sourceError, "An app that has exited must not report a transient index error")
    }

    func testUsageIncrementalScanDoesNotDoubleCount() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        let log = home.appendingPathComponent(
            ".codex/sessions/2033/05/18/rollout-2033-05-18T03-33-20-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        try write(
            """
            {"timestamp":"2033-05-18T03:33:19Z","type":"turn_context","payload":{"model":"gpt-5.6-sol"}}
            {"timestamp":"2033-05-18T03:33:20Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":30,"cached_input_tokens":12,"output_tokens":7}}}}
            """ + "\n", to: log)
        try touch(log, at: timestamp)
        let collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
            files: FileSupport()
        )
        let first = try XCTUnwrap(collector.collect())
        let second = try XCTUnwrap(collector.collect())
        XCTAssertEqual(first.tools["codex"], UsageEntry(input: 18, output: 7, cache: 12))
        XCTAssertEqual(second.tools["codex"], first.tools["codex"])
        XCTAssertEqual(second.total, first.total)
        XCTAssertEqual(
            second.models?["gpt-5.6-sol"], UsageEntry(input: 18, output: 7, cache: 12))
    }

    /// 断点恰好落在 turn_context 之后：恢复扫描时没有新的 turn_context，
    /// Codex 计数必须归属到 offsets 里持久化的"当前模型"，而不是丢失归属
    func testCodexIncrementalResumeKeepsModelAttribution() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        let log = home.appendingPathComponent(
            ".codex/sessions/2033/05/18/rollout-2033-05-18T03-33-20-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        try write(
            """
            {"timestamp":"2033-05-18T03:33:19Z","type":"turn_context","payload":{"model":"gpt-5.6-sol"}}
            {"timestamp":"2033-05-18T03:33:20Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":30,"cached_input_tokens":12,"output_tokens":7}}}}
            """ + "\n", to: log)
        try touch(log, at: timestamp)
        var collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
            files: FileSupport()
        )
        _ = try collector.collect()

        let later = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:34:20Z"))
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(
            contentsOf: Data(
                """
                {"timestamp":"2033-05-18T03:34:20Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":40,"cached_input_tokens":2,"output_tokens":9}}}}
                """.utf8 + [0x0A]))
        try handle.closeFile()
        try touch(log, at: later)
        collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: later),
            files: FileSupport()
        )
        let resumed = try XCTUnwrap(collector.collect())
        XCTAssertEqual(
            resumed.tools["codex"], UsageEntry(input: 18 + 38, output: 7 + 9, cache: 12 + 2))
        XCTAssertEqual(
            resumed.models?["gpt-5.6-sol"],
            UsageEntry(input: 18 + 38, output: 7 + 9, cache: 12 + 2))
        XCTAssertNil(resumed.models?["未知模型"])
    }

    /// 旧版 daily 表没有 model 列：迁移应丢弃旧聚合并重扫日志，重建出带模型的计数
    func testLegacyDailySchemaRebuildsWithModelDimension() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        let log = home.appendingPathComponent(
            ".codex/sessions/2033/05/18/rollout-2033-05-18T03-33-20-12345678-1234-1234-1234-123456789abc.jsonl"
        )
        try write(
            """
            {"timestamp":"2033-05-18T03:33:19Z","type":"turn_context","payload":{"model":"gpt-5.6-sol"}}
            {"timestamp":"2033-05-18T03:33:20Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":30,"cached_input_tokens":12,"output_tokens":7}}}}
            """ + "\n", to: log)
        try touch(log, at: timestamp)

        let databasePath = home.appendingPathComponent(".ai-statusbar/usage.sqlite")
        try FileManager.default.createDirectory(
            at: databasePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacy = try SQLiteDatabase(path: databasePath.path)
        try legacy.execute(
            """
            CREATE TABLE daily(date TEXT, tool TEXT, input INT, output INT, cache INT,
                PRIMARY KEY(date, tool))
            """)
        try legacy.execute(
            "INSERT INTO daily VALUES('2033-05-18','codex',999,999,999)")
        try legacy.execute(
            "CREATE TABLE offsets(path TEXT PRIMARY KEY, offset INT, mtime REAL, last_key TEXT)")
        try legacy.execute(
            "INSERT INTO offsets VALUES(?, 0, 0, NULL)", binds: [.text(log.path)])

        let collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: timestamp),
            files: FileSupport()
        )
        let data = try XCTUnwrap(collector.collect())
        // 旧聚合（999）被丢弃，重扫后只有日志里的真实计数，且带模型维度
        XCTAssertEqual(data.tools["codex"], UsageEntry(input: 18, output: 7, cache: 12))
        XCTAssertEqual(data.models?["gpt-5.6-sol"], UsageEntry(input: 18, output: 7, cache: 12))
    }

    /// ZCode 用量走 db.sqlite 的 model_usage：历史行按 started_at 回填各自日期，
    /// cancelled/error 行不计；重复采集不双计
    func testZcodeUsageReadsModelUsageDatabaseWithHistoryBackfill() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        let dbDirectory = home.appendingPathComponent(".zcode/cli/db")
        try FileManager.default.createDirectory(
            at: dbDirectory, withIntermediateDirectories: true)
        let zcode = try SQLiteDatabase(
            path: dbDirectory.appendingPathComponent("db.sqlite").path)
        try zcode.execute(
            """
            CREATE TABLE model_usage(
                id TEXT PRIMARY KEY, model_id TEXT, status TEXT, started_at INTEGER,
                input_tokens INTEGER, output_tokens INTEGER, cache_read_input_tokens INTEGER)
            """)
        // 今天一条 + 三天前一条；cancelled/error 数值无效应被忽略
        try zcode.execute(
            "INSERT INTO model_usage VALUES('r1','GLM-5.3','completed',?,?,?,?)",
            binds: [
                .integer(Int64((now - 60) * 1000)), .integer(200), .integer(30),
                .integer(50),
            ])
        try zcode.execute(
            "INSERT INTO model_usage VALUES('r2','GLM-5.2','completed',?,?,?,?)",
            binds: [
                .integer(Int64((now - 3 * 86_400) * 1000)), .integer(1000), .integer(70),
                .integer(300),
            ])
        try zcode.execute(
            "INSERT INTO model_usage VALUES('r3','GLM-5.3','cancelled',?,?,?,?)",
            binds: [.integer(Int64((now - 60) * 1000)), .integer(999), .integer(999), .integer(999)])
        try zcode.execute(
            "INSERT INTO model_usage VALUES('r4','GLM-5.3','error',?,?,?,?)",
            binds: [.integer(Int64((now - 60) * 1000)), .integer(888), .integer(888), .integer(888)])

        var collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            files: FileSupport()
        )
        let first = try XCTUnwrap(collector.collect())
        // 今日视图只含今天的请求（input 已扣掉 cache 读）
        XCTAssertEqual(first.tools["zcode"], UsageEntry(input: 150, output: 30, cache: 50))
        XCTAssertEqual(first.models?["glm-5.3"], UsageEntry(input: 150, output: 30, cache: 50))
        // 近七日聚合包含历史行，且落到各自日期（r2 不进今日）
        let weeklyTotal = UsageEntry(input: 150 + 700, output: 30 + 70, cache: 50 + 300)
        XCTAssertEqual(first.weekly?.tools["zcode"], weeklyTotal)
        XCTAssertEqual(first.weekly?.models?["glm-5.2"], UsageEntry(input: 700, output: 70, cache: 300))

        // 第二次采集：快照已建，差分为零，不双计
        collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            files: FileSupport()
        )
        let second = try XCTUnwrap(collector.collect())
        XCTAssertEqual(second.tools["zcode"], first.tools["zcode"])
        XCTAssertEqual(second.weekly?.tools["zcode"], weeklyTotal)
    }

    /// 首次切换到 db 数据源时，此前 rollout 文件扫描记入的 zcode 行应被清掉重记，防双计
    func testZcodeDatabaseReplacesFileScanRowsOnFirstRun() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        // 预置：daily 里已有文件扫描记入的假数据（999），且尚无 zcode_snap
        let databasePath = home.appendingPathComponent(".ai-statusbar/usage.sqlite")
        try FileManager.default.createDirectory(
            at: databasePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let preexisting = try SQLiteDatabase(path: databasePath.path)
        try preexisting.execute(
            """
            CREATE TABLE daily(date TEXT, tool TEXT, model TEXT NOT NULL DEFAULT '',
                input INT, output INT, cache INT, PRIMARY KEY(date, tool, model))
            """)
        try preexisting.execute(
            "INSERT INTO daily VALUES(?, 'zcode', '', 999, 999, 999)",
            binds: [.text(DateSupport.localDay(now))])

        let dbDirectory = home.appendingPathComponent(".zcode/cli/db")
        try FileManager.default.createDirectory(
            at: dbDirectory, withIntermediateDirectories: true)
        let zcode = try SQLiteDatabase(
            path: dbDirectory.appendingPathComponent("db.sqlite").path)
        try zcode.execute(
            """
            CREATE TABLE model_usage(
                id TEXT PRIMARY KEY, model_id TEXT, status TEXT, started_at INTEGER,
                input_tokens INTEGER, output_tokens INTEGER, cache_read_input_tokens INTEGER)
            """)
        try zcode.execute(
            "INSERT INTO model_usage VALUES('r1','GLM-5.3','completed',?,?,?,?)",
            binds: [.integer(Int64(now * 1000)), .integer(100), .integer(10), .integer(0)])

        let collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            files: FileSupport()
        )
        let data = try XCTUnwrap(collector.collect())
        XCTAssertEqual(data.tools["zcode"], UsageEntry(input: 100, output: 10, cache: 0))
    }

    /// db.sqlite 不存在（旧版 ZCode / 未安装）时回退 rollout 文件扫描
    func testZcodeFallsBackToRolloutFilesWhenDatabaseMissing() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = try XCTUnwrap(DateSupport.timestamp("2033-05-18T03:33:20Z"))
        let log = home.appendingPathComponent(
            ".zcode/cli/rollout/model-io-sess_test-1234.jsonl")
        try write(
            """
            {"completedAt":"2033-05-18T03:33:19Z","model":{"modelId":"GLM-5.3"},"response":{"usage":{"inputTokens":20,"outputTokens":6,"cacheReadTokens":11}}}
            """ + "\n", to: log)
        try touch(log, at: now)
        let collector = UsageCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: now),
            files: FileSupport()
        )
        let data = try XCTUnwrap(collector.collect())
        XCTAssertEqual(data.tools["zcode"], UsageEntry(input: 9, output: 6, cache: 11))
        XCTAssertEqual(data.models?["glm-5.3"], UsageEntry(input: 9, output: 6, cache: 11))
    }

    /// 采集结果缓存：TTL 内命中、过期/缺失返回 nil、文件按私有权限落盘。
    /// 新鲜度以文件 mtime 为准，now 必须用真实时钟（save 落盘的 mtime 是墙钟）。
    func testCollectorCacheFreshnessAndPermissions() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let path = CollectorCache.path(home: home.path)
        let payload = Data(#"{"updated_at":"09:00:00","tools":[]}"#.utf8)
        let now = Date().timeIntervalSince1970

        XCTAssertNil(CollectorCache.loadFresh(path: path, now: now), "文件缺失应返回 nil")

        CollectorCache.save(payload, to: path)
        XCTAssertEqual(CollectorCache.loadFresh(path: path, now: now + 1), payload)
        XCTAssertNil(
            CollectorCache.loadFresh(path: path, now: now + CollectorCache.ttl + 5),
            "超过 TTL 即过期，改由调用方全量采集（余量覆盖 save 落盘的毫秒级延迟）")

        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.uint16Value, 0o600)
    }

    /// 缓存内容是一份标准 --json 输出：编码 → 落盘 → 读回 → 以 snake_case
    /// 解码 → SwiftBar 渲染，全链路与 CLI 两个输出模式保持同一契约。
    func testCollectorCacheRoundTripsThroughStatusData() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let path = CollectorCache.path(home: home.path)

        let collector = LingmouCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 1))
        let data = try collector.jsonData()
        CollectorCache.save(data, to: path)
        let cached = try XCTUnwrap(CollectorCache.loadFresh(path: path, now: Date().timeIntervalSince1970))
        XCTAssertEqual(cached, data)

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(StatusData.self, from: cached)
        XCTAssertTrue(collector.renderSwiftBar(decoded).contains("C=Codex App"))
    }
}

// MARK: - Kimi 凭证代续期

extension CollectorTests {
    private func kimiRefreshJWT(exp: TimeInterval) -> String {
        let payload = "{\"exp\":\(Int(exp))}"
        let base64 = Data(payload.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "h.\(base64).s"
    }

    /// 构造与真实磁盘一致的加密 token-store（safeStorage v10）。
    private func kimiRefreshEncryptedStore(
        home: URL, expiredAccess: String, refresh: String
    ) throws -> (path: URL, original: String) {
        let plain: JSONObject = [
            "origin": "https://www.kimi.com",
            "tokens": [
                "access_token": expiredAccess, "refresh_token": refresh, "msh_user_id": "u",
            ] as JSONObject,
        ]
        let payload = KimiSafeStorage.encryptTokenStore(
            plain: plain, keyProvider: { _, _ in Data("test-password".utf8) })
        let body = "{\"data\":\"\(payload ?? "")\",\"encryption\":\"safeStorage.v1\"}"
        let path = home.appendingPathComponent(
            "Library/Application Support/kimi-desktop/bridge-store/token-store.json")
        try write(body, to: path)
        return (path, body)
    }

    private func kimiRefreshCollector(
        home: URL, refreshHours: Int,
        processes: ProcessSupport? = nil,
        requestOverride: @escaping (URLRequest) -> JSONObject?
    ) -> QuotaCollector {
        QuotaCollector(
            environment: CollectorEnvironment(homeDirectory: home.path, now: 2_000_000_000),
            settings: CollectorSettings(
                onlineQuota: true, kimiTokenDecrypt: true, kimiTokenRefreshHours: refreshHours),
            files: FileSupport(),
            processes: processes,
            requestOverride: requestOverride,
            kimiKeychainOverride: { _, _ in Data("test-password".utf8) })
    }

    func testKimiSafeStorageEncryptRoundtrip() throws {
        let plain: JSONObject = [
            "origin": "https://www.kimi.com",
            "tokens": ["access_token": "a.b.c", "refresh_token": "r"] as JSONObject,
        ]
        let provider: (String, String) -> Data? = { _, _ in Data("roundtrip".utf8) }
        let payload = KimiSafeStorage.encryptTokenStore(plain: plain, keyProvider: provider)
        XCTAssertNotNil(payload)
        let decoded = KimiSafeStorage.decryptTokenStore(payload: payload!, keyProvider: provider)
        XCTAssertEqual(decoded?["origin"] as? String, "https://www.kimi.com")
        XCTAssertEqual((decoded?["tokens"] as? JSONObject)?["refresh_token"] as? String, "r")
    }

    func testKimiTokenRefreshRenewsAndWritesBackWhenAppClosed() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let expired = kimiRefreshJWT(exp: 2_000_000_000 - 3_600)
        let store = try kimiRefreshEncryptedStore(
            home: home, expiredAccess: expired, refresh: "refresh-old")
        var refreshAuthorizations: [String] = []
        let newAccess = kimiRefreshJWT(exp: 2_000_000_000 + 600)
        let quota = kimiRefreshCollector(home: home, refreshHours: 2) { request in
            switch request.url?.path {
            case "/api/auth/token/refresh":
                refreshAuthorizations.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                return ["access_token": newAccess, "refresh_token": "refresh-new"]
            case "/apiv2/kimi.gateway.membership.v2.MembershipService/GetSubscriptionStats":
                return [
                    "subscriptionBalance": [
                        "amountUsedRatio": 0.42, "kimiCodeUsedRatio": 0.1,
                        "expireTime": "2034-05-12T03:33:20Z",
                    ] as JSONObject,
                ]
            case "/apiv2/kimi.gateway.membership.v2.MembershipService/GetSubscription":
                return ["subscription": ["goods": ["title": "Allegro"]] as JSONObject]
            default:
                return nil
            }
        }.collect()
        XCTAssertEqual(refreshAuthorizations, ["Bearer refresh-old"])
        XCTAssertEqual(quota["kimi-work"]??.plan, "Allegro")
        XCTAssertEqual(quota["kimi-work"]??.windows.first?.usedPercent, 42.0)
        XCTAssertEqual(quota["kimi-work"]??.updatedAt, 2_000_000_000)
        // 回写：加密形态保留，新凭证可被同一口令解开。
        let rewritten = try String(contentsOf: store.path, encoding: .utf8)
        let object = JSONValue.object(from: rewritten)
        XCTAssertNotNil(JSONValue.string(object?["encryption"]))
        let payload = JSONValue.string(object?["data"])
        let plain = KimiSafeStorage.decryptTokenStore(
            payload: payload!, keyProvider: { _, _ in Data("test-password".utf8) })
        let tokens = plain?["tokens"] as? JSONObject
        XCTAssertEqual(tokens?["access_token"] as? String, newAccess)
        XCTAssertEqual(tokens?["refresh_token"] as? String, "refresh-new")
        // 原文件有备份；续期节流状态已记账。
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: home.appendingPathComponent(".ai-statusbar/kimi-token-store-backup.json").path))
        let state = try String(
            contentsOf: home.appendingPathComponent(".ai-statusbar/kimi-token-refresh.json"),
            encoding: .utf8)
        XCTAssertTrue(state.contains("2.0e9") || state.contains("2000000000"))
    }

    func testKimiTokenRefreshSkippedWhileKimiAppRunning() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let expired = kimiRefreshJWT(exp: 2_000_000_000 - 3_600)
        let store = try kimiRefreshEncryptedStore(
            home: home, expiredAccess: expired, refresh: "refresh-old")
        let processes = ProcessSupport { executable, arguments, _ in
            executable == "/bin/ps" && arguments.contains("comm=")
                ? "/Applications/Kimi.app/Contents/MacOS/Kimi" : ""
        }
        var refreshed = false
        _ = kimiRefreshCollector(home: home, refreshHours: 2, processes: processes) { request in
            if request.url?.path == "/api/auth/token/refresh" { refreshed = true }
            return nil
        }.collect()
        XCTAssertFalse(refreshed)
        // App 在线时灵眸不碰凭证文件。
        XCTAssertEqual(try String(contentsOf: store.path, encoding: .utf8), store.original)
    }

    func testKimiTokenRefreshThrottledWithinConfiguredInterval() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let expired = kimiRefreshJWT(exp: 2_000_000_000 - 3_600)
        let store = try kimiRefreshEncryptedStore(
            home: home, expiredAccess: expired, refresh: "refresh-old")
        try write(
            "{\"lastAttemptAt\":1999999400}",
            to: home.appendingPathComponent(".ai-statusbar/kimi-token-refresh.json"))
        var refreshed = false
        _ = kimiRefreshCollector(home: home, refreshHours: 2) { request in
            if request.url?.path == "/api/auth/token/refresh" { refreshed = true }
            return nil
        }.collect()
        XCTAssertFalse(refreshed)
        XCTAssertEqual(try String(contentsOf: store.path, encoding: .utf8), store.original)
    }

    func testKimiTokenRefreshDisabledLeavesStoreUntouched() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let expired = kimiRefreshJWT(exp: 2_000_000_000 - 3_600)
        let store = try kimiRefreshEncryptedStore(
            home: home, expiredAccess: expired, refresh: "refresh-old")
        var refreshed = false
        let quota = kimiRefreshCollector(home: home, refreshHours: 0) { request in
            if request.url?.path == "/api/auth/token/refresh" { refreshed = true }
            return nil
        }.collect()
        XCTAssertFalse(refreshed)
        XCTAssertNil(quota["kimi-work"] ?? nil)
        XCTAssertEqual(try String(contentsOf: store.path, encoding: .utf8), store.original)
    }
}
