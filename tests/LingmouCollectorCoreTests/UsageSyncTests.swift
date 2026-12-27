import Foundation
import XCTest

@testable import LingmouCollectorCore

final class UsageSyncTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func day(
        _ date: String, _ tool: String, model: String = "", input: Int = 1, output: Int = 2,
        cache: Int = 3
    ) -> UsageSyncDay {
        UsageSyncDay(
            date: date, tool: tool, model: model, input: input, output: output, cache: cache)
    }

    private func syncFile(device: String, name: String, updatedAt: TimeInterval, daily: [UsageSyncDay])
        throws -> Data
    {
        try UsageSync.encode(
            UsageSyncFile(device: device, name: name, updatedAt: updatedAt, daily: daily))
    }

    func testMergedDailySumsAcrossDevices() {
        let merged = UsageSync.mergedDaily([
            [day("2026-08-15", "kimi", model: "kimi-code/k3", input: 10, output: 20, cache: 30)],
            [
                day("2026-08-15", "kimi", model: "kimi-code/k3", input: 1, output: 2, cache: 3),
                day("2026-08-15", "zcode", model: "GLM-5.3", input: 5, output: 5, cache: 5),
                day("2026-08-14", "kimi", model: "kimi-code/k3", input: 7, output: 0, cache: 0),
            ],
        ])
        XCTAssertEqual(merged.byTool["2026-08-15"]?["kimi"]?.input, 11)
        XCTAssertEqual(merged.byTool["2026-08-15"]?["kimi"]?.output, 22)
        XCTAssertEqual(merged.byTool["2026-08-15"]?["kimi"]?.cache, 33)
        XCTAssertEqual(merged.byTool["2026-08-15"]?["zcode"]?.input, 5)
        XCTAssertEqual(merged.byTool["2026-08-14"]?["kimi"]?.input, 7)
        XCTAssertNil(merged.byTool["2026-08-13"])
        // 模型视图：kimi-code/k3 归一为 kimi-k3，跨设备同键求和
        XCTAssertEqual(merged.byModel["2026-08-15"]?["kimi-k3"]?.input, 11)
        XCTAssertEqual(merged.byModel["2026-08-15"]?["kimi-k3"]?.cache, 33)
        XCTAssertEqual(merged.byModel["2026-08-14"]?["kimi-k3"]?.input, 7)
    }

    /// 同一模型的不同叫法合并为一个键：Kimi K3 在 Kimi Code 记作 k3（或
    /// kimi-code/k3）、Hermes 记作 kimi-k3、Kimi Work 记作 k3-agent 及旧内部 ID。
    func testMergedDailyMergesK3Aliases() {
        let merged = UsageSync.mergedDaily([
            [
                day("2026-08-15", "kimi", model: "kimi-code/k3", input: 10, output: 0, cache: 0),
                day("2026-08-15", "claude", model: "k3", input: 1, output: 2, cache: 3),
                day("2026-08-15", "hermes", model: "kimi-k3", input: 100, output: 0, cache: 0),
                day("2026-08-15", "kimi-work", model: "k3-agent", input: 1000, output: 0, cache: 0),
                day("2026-08-15", "kimi-work", model: "k3-agent-ultra", input: 10000),
                day("2026-08-15", "kimi-work", model: "k3-agent-swarm", input: 100000),
            ]
        ])
        XCTAssertEqual(merged.byModel["2026-08-15"]?["kimi-k3"]?.input, 111111)
        XCTAssertEqual(merged.byModel["2026-08-15"]?["kimi-k3"]?.cache, 9)
        for alias in ["k3", "k3-agent", "k3-agent-ultra", "k3-agent-swarm"] {
            XCTAssertNil(merged.byModel["2026-08-15"]?[alias])
        }
    }

    func testMergedDailyMergesK28PreviewAliases() {
        let merged = UsageSync.mergedDaily([
            [
                day("2026-10-30", "kimi-work", model: "k2d8-preview", input: 10),
                day("2026-10-30", "kimi-work", model: "k2d6-agent", input: 1),
                day("2026-10-30", "kimi-work", model: "k28-preview", input: 100),
                day("2026-10-30", "kimi-work", model: "k28-agent-preview", input: 1000),
            ]
        ])
        XCTAssertEqual(merged.byModel["2026-10-30"]?["k2.8-preview"]?.input, 1111)
        for alias in ["k2d8-preview", "k2d6-agent", "k28-preview", "k28-agent-preview"] {
            XCTAssertNil(merged.byModel["2026-10-30"]?[alias])
        }
    }

    func testMergedDailyMergesK31ProAliases() {
        let merged = UsageSync.mergedDaily([
            [
                day("2026-10-30", "kimi", model: "kimi-code/k3.1-pro", input: 10, output: 20, cache: 30),
                day("2026-10-30", "kimi-work", model: "k3d1-agent", input: 1, output: 2, cache: 3),
                day("2026-10-30", "kimi", model: "k3.1-pro-highspeed", input: 100),
            ]
        ])
        XCTAssertEqual(merged.byModel["2026-10-30"]?["k3.1-pro"]?.input, 11)
        XCTAssertEqual(merged.byModel["2026-10-30"]?["k3.1-pro"]?.output, 22)
        XCTAssertEqual(merged.byModel["2026-10-30"]?["k3.1-pro"]?.cache, 33)
        XCTAssertEqual(merged.byModel["2026-10-30"]?["k3.1-pro-highspeed"]?.input, 100)
        XCTAssertNil(merged.byModel["2026-10-30"]?["k3d1-agent"])
    }

    /// 模型名归一：大小写与路径前缀合并为同一键，空名归入未知桶
    func testMergedDailyNormalizesModelKeys() {
        let merged = UsageSync.mergedDaily([
            [
                day("2026-08-15", "zcode", model: "GLM-5.3", input: 10, output: 0, cache: 0),
                day("2026-08-15", "hermes", model: "glm-5.3", input: 1, output: 2, cache: 3),
                day("2026-08-15", "claude", model: "glm-5.2", input: 4, output: 5, cache: 6),
                day("2026-08-15", "codex", model: "", input: 7, output: 0, cache: 0),
            ]
        ])
        XCTAssertEqual(merged.byModel["2026-08-15"]?["glm-5.3"]?.input, 11)
        XCTAssertEqual(merged.byModel["2026-08-15"]?["glm-5.2"]?.output, 5)
        XCTAssertEqual(merged.byModel["2026-08-15"]?["未知模型"]?.input, 7)
        XCTAssertNil(merged.byModel["2026-08-15"]?["kimi-code/k3"])
    }

    /// 旧版同步文件没有 model 字段：解码回退空串；新编码始终写出 model，旧版 App 忽略未知键
    func testOldSyncFileWithoutModelFieldDecodes() throws {
        let json = """
            {"device":"A","name":"mac-a","updated_at":100,
             "daily":[{"date":"2026-08-15","tool":"kimi","input":1,"output":2,"cache":3}]}
            """
        let file = try XCTUnwrap(UsageSync.decode(Data(json.utf8)))
        XCTAssertEqual(file.daily, [day("2026-08-15", "kimi")])
        let encoded = String(decoding: try UsageSync.encode(file), as: UTF8.self)
        XCTAssertTrue(encoded.contains("\"model\""))
    }

    func testLoadRemotesDedupesSameDeviceAndSkipsInvalid() throws {
        let directory = try temporaryDirectory()
        let files = FileSupport()
        try write(
            try syncFile(device: "A", name: "mac-a", updatedAt: 100, daily: [day("2026-08-15", "kimi")]),
            to: directory.appendingPathComponent("usage-A.json"))
        // iCloud 冲突副本：同设备不同文件名，内容里的设备标识才是键
        try write(
            try syncFile(device: "A", name: "mac-a", updatedAt: 200, daily: [day("2026-08-15", "kimi", input: 9)]),
            to: directory.appendingPathComponent("usage-A 2.json"))
        try write(
            try syncFile(device: "B", name: "mac-b", updatedAt: 150, daily: []),
            to: directory.appendingPathComponent("usage-B.json"))
        try write(Data("not json".utf8), to: directory.appendingPathComponent("usage-bad.json"))
        try write(Data("{}".utf8), to: directory.appendingPathComponent("notes.json"))

        let remotes = UsageSync.loadRemotes(directory: directory.path, files: files)
        XCTAssertEqual(remotes.count, 2)
        let deviceA = remotes.first { $0.device == "A" }
        XCTAssertEqual(deviceA?.updatedAt, 200)
        XCTAssertEqual(deviceA?.daily.first?.input, 9)
        XCTAssertNotNil(remotes.first { $0.device == "B" })
    }

    func testExportRetentionAndStableOrder() {
        let now = Date().timeIntervalSince1970
        let oldDate = UsageSyncDay.dateForTesting(
            secondsFromNow: -366 * 86_400, now: now)
        let edgeDate = UsageSyncDay.dateForTesting(
            secondsFromNow: -364 * 86_400, now: now)
        let device = UsageSync.DeviceIdentity(id: "A", name: "mac-a")
        let file = UsageSync.exportFile(
            device: device,
            daily: [
                day("2026-08-15", "zcode"), day(oldDate, "kimi"), day("2026-08-15", "codex"),
                day(edgeDate, "kimi"),
            ],
            now: now)
        XCTAssertEqual(file.daily.map(\.date), [edgeDate, "2026-08-15", "2026-08-15"])
        XCTAssertEqual(file.daily.map(\.tool), ["kimi", "codex", "zcode"])
        XCTAssertEqual(file.device, "A")
    }

    func testWriteExportThrottleAndHeartbeat() throws {
        let root = try temporaryDirectory()
        let directory = root.appendingPathComponent("sync").path
        let statePath = root.appendingPathComponent("sync-state.json").path
        let files = FileSupport()
        let device = UsageSync.DeviceIdentity(id: "A", name: "mac-a")
        var daily = [day("2026-08-15", "kimi", input: 1)]

        // 首次：写出
        var result = UsageSync.writeExport(
            directory: directory, device: device, daily: daily, now: 1_000,
            statePath: statePath, files: files)
        XCTAssertTrue(result.written)
        XCTAssertEqual(result.lastWrite, 1_000)

        // 数据未变且在节流窗口内：跳过
        result = UsageSync.writeExport(
            directory: directory, device: device, daily: daily, now: 1_010,
            statePath: statePath, files: files)
        XCTAssertFalse(result.written)
        XCTAssertEqual(result.lastWrite, 1_000)

        // 数据变化但仍在节流窗口：延迟到窗口过后
        daily = [day("2026-08-15", "kimi", input: 2)]
        result = UsageSync.writeExport(
            directory: directory, device: device, daily: daily, now: 1_030,
            statePath: statePath, files: files)
        XCTAssertFalse(result.written)
        result = UsageSync.writeExport(
            directory: directory, device: device, daily: daily, now: 1_061,
            statePath: statePath, files: files)
        XCTAssertTrue(result.written)
        XCTAssertEqual(result.lastWrite, 1_061)

        // 数据未变超过心跳间隔：刷新 updatedAt
        result = UsageSync.writeExport(
            directory: directory, device: device, daily: daily,
            now: 1_061 + UsageSync.heartbeatInterval, statePath: statePath, files: files)
        XCTAssertTrue(result.written)

        // 写出的文件可被 loadRemotes 读回
        let remotes = UsageSync.loadRemotes(directory: directory, files: files)
        XCTAssertEqual(remotes.count, 1)
        XCTAssertEqual(remotes.first?.daily.first?.input, 2)
    }

    func testUsageDataBuildsTodayAndHeatmapFromMerged() {
        let now = Date().timeIntervalSince1970
        let today = DateSupport.localDay(now)
        let yesterday = DateSupport.localDay(now - 86_400)
        let usage = UsageCollector.usageData(
            from: UsageSync.mergedDaily([
                [
                    day(today, "kimi", input: 10, output: 20, cache: 30),
                    day(yesterday, "zcode", input: 100, output: 0, cache: 0),
                ],
                [day(today, "kimi", input: 1, output: 2, cache: 3)],
            ]),
            now: now)
        XCTAssertEqual(usage.tools["kimi"]?.input, 11)
        XCTAssertEqual(usage.total.input, 11)
        XCTAssertEqual(usage.total.output, 22)
        XCTAssertNotNil(usage.heatmap)
        XCTAssertEqual(usage.heatmap?.isEmpty, false)
        XCTAssertEqual((usage.heatmap?.count ?? 0) % 7, 0)
        XCTAssertEqual(
            usage.heatmap?.first { !$0.future && $0.date == yesterday }?.total, 100)
        XCTAssertEqual(usage.heatmax ?? 0, 100)
        XCTAssertEqual(usage.dailyModels?[today]?["未知模型"]?.input, 11)
        XCTAssertEqual(usage.dailyModels?[yesterday]?["未知模型"]?.input, 100)
        XCTAssertEqual(usage.dailyToolModels?[today]?["kimi"]?["未知模型"]?.input, 11)
        XCTAssertEqual(usage.dailyToolModels?[yesterday]?["zcode"]?["未知模型"]?.input, 100)
    }

    func testUsageDataBuildsWeeklyAndMonthlyRanges() {
        let now = Date().timeIntervalSince1970
        let calendar = Calendar.current
        let todayDate = calendar.startOfDay(for: Date(timeIntervalSince1970: now))
        func dayKey(_ offset: Int) -> String {
            let date = calendar.date(byAdding: .day, value: -offset, to: todayDate) ?? todayDate
            return DateSupport.localDay(date.timeIntervalSince1970)
        }
        let usage = UsageCollector.usageData(
            from: UsageSync.mergedDaily([[
                day(dayKey(0), "kimi", input: 10, output: 0, cache: 0),
                day(dayKey(6), "kimi", input: 100, output: 0, cache: 0),
                day(dayKey(7), "zcode", input: 1000, output: 0, cache: 0),
                day(dayKey(29), "claude", input: 5, output: 0, cache: 0),
                day(dayKey(30), "hermes", input: 7, output: 0, cache: 0),
            ]]),
            now: now)
        // 近七日窗口 = 今日 + 前 6 天：同工具跨天累加，第 7 天以前不参与
        XCTAssertEqual(usage.weekly?.tools["kimi"]?.input, 110)
        XCTAssertNil(usage.weekly?.tools["zcode"])
        XCTAssertEqual(usage.weekly?.total.input, 110)
        // 近30日窗口 = 今日 + 前 29 天：纳入第 7/29 天，排除第 30 天
        XCTAssertEqual(usage.monthly?.tools["kimi"]?.input, 110)
        XCTAssertEqual(usage.monthly?.tools["zcode"]?.input, 1000)
        XCTAssertEqual(usage.monthly?.tools["claude"]?.input, 5)
        XCTAssertNil(usage.monthly?.tools["hermes"])
        XCTAssertEqual(usage.monthly?.total.input, 1115)
    }

    func testYearToDateIncludesJanuaryAndLeapDayAcrossDevices() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 12, day: 30, hour: 12)))
        let daily = UsageSync.mergedDaily([
            [
                day("2023-12-31", "kimi", model: "k3", input: 1000),
                day("2024-01-01", "kimi", model: "k3", input: 10),
                day("2024-02-29", "kimi", model: "k3", input: 20),
                day("2024-12-31", "kimi", model: "k3", input: 2000),
            ],
            [day("2024-12-30", "hermes", model: "kimi-k3", input: 30)],
        ])
        let usage = UsageCollector.usageData(from: daily, now: now.timeIntervalSince1970)
        let year = try XCTUnwrap(usage.yearly)
        XCTAssertEqual(year.total, UsageEntry(input: 60, output: 6, cache: 9))
        XCTAssertEqual(year.tools["kimi"]?.input, 30)
        XCTAssertEqual(year.tools["hermes"]?.input, 30)
        XCTAssertEqual(year.models?["kimi-k3"], year.total)
        let prices = ["moonshotai/kimi-k3": ModelUnitPrice(input: 1, output: 0, cacheRead: 0)]
        let costs = try XCTUnwrap(ModelPricing.periods(for: usage, prices: prices))
        XCTAssertEqual(costs.yearly?.amountUsd, 60)
        XCTAssertEqual(costs.yearlyByTool?["kimi"]?.amountUsd, 30)
        XCTAssertEqual(costs.yearlyByTool?["hermes"]?.amountUsd, 30)

        let january = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 1, day: 1, hour: 12)))
        let newYear = UsageCollector.usageData(from: daily, now: january.timeIntervalSince1970)
        XCTAssertEqual(newYear.yearly?.total, newYear.total)
        XCTAssertEqual(newYear.yearly?.total.input, 10)
        XCTAssertEqual(newYear.weekly?.total.input, 1010)
    }

    func testStatusDataEncodesSyncFieldsWithSnakeCase() throws {
        let usage = UsageCollector.usageData(
            from: MergedDaily(), now: Date().timeIntervalSince1970)
        let status = UsageSyncStatus(
            enabled: true, dir: "/tmp/lingmou-sync", device: "A", name: "mac-a",
            sources: [UsageSyncSource(device: "A", name: "mac-a", updatedAt: 1_000, days: 42)])
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let payload = try encoder.encode(
            StatusData(updatedAt: "12:00:00", tools: [], usage: usage, usageMerged: usage, sync: status))
        let text = String(decoding: payload, as: UTF8.self)
        XCTAssertTrue(text.contains("\"usage_merged\""))
        XCTAssertTrue(text.contains("\"sync\""))
        XCTAssertTrue(text.contains("\"updated_at\""))
        XCTAssertTrue(text.contains("\"sources\""))
        XCTAssertTrue(text.contains("\"daily_models\""))
    }

    func testSettingsLoadUsageSync() throws {
        let root = try temporaryDirectory()
        let settingsPath = root.appendingPathComponent("settings.json").path
        try write(
            Data(
                #"{"usage_sync":{"enabled":true,"dir":"/tmp/lingmou-sync"}}"#.utf8),
            to: URL(fileURLWithPath: settingsPath))
        let settings = CollectorSettings.load(path: settingsPath, files: FileSupport())
        XCTAssertTrue(settings.usageSyncEnabled)
        XCTAssertEqual(settings.usageSyncDir, "/tmp/lingmou-sync")

        // 空目录回落为 nil（用默认 iCloud 目录）
        try write(
            Data(#"{"usage_sync":{"enabled":true,"dir":"  "}}"#.utf8),
            to: URL(fileURLWithPath: settingsPath))
        XCTAssertNil(CollectorSettings.load(path: settingsPath, files: FileSupport()).usageSyncDir)
    }

    func testDeviceIdentityStableAcrossCalls() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let files = FileSupport()
        let first = UsageSync.deviceIdentity(home: root.path, files: files)
        let second = UsageSync.deviceIdentity(home: root.path, files: files)
        XCTAssertEqual(first.id, second.id)
        XCTAssertFalse(first.id.isEmpty)
    }

    func testDefaultDirectoryPointsToICloudDrive() {
        let path = UsageSync.defaultDirectory(home: "/fake-home")
        XCTAssertEqual(
            path, "/fake-home/Library/Mobile Documents/com~apple~CloudDocs/灵眸")
    }
}

private extension UsageSyncDay {
    /// 仅供测试：相对 now 偏移秒数生成 yyyy-MM-dd
    static func dateForTesting(secondsFromNow: TimeInterval, now: TimeInterval) -> String {
        DateSupport.localDay(now + secondsFromNow)
    }
}
