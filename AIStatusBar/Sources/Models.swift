import Foundation

// 数据模型：对应 lingmou-collector --json 输出的 JSON 契约，各前端共用。

// MARK: - 数据模型（对应 lingmou-collector --json 的输出）

struct BusyItem: Codable, Hashable {
    let id: String
    let title: String
    var subagent: Bool? = nil
}

struct QuotaComponent: Codable, Hashable {
    let key: String
    let label: String
    let usedPercent: Double
}

struct QuotaWindow: Codable, Hashable {
    let kind: String
    let label: String
    let usedPercent: Double
    let resetsAt: Int
    let windowMinutes: Int?
    let components: [QuotaComponent]?
}

struct ToolQuota: Codable {
    let plan: String?
    let windows: [QuotaWindow]
    let updatedAt: Int
    let notice: String?
}

struct ToolStatus: Codable {
    let key: String
    let letter: String
    let name: String
    let state: String          // busy / idle / off
    let busyCount: Int
    let busyItems: [BusyItem]
    let detail: String
    let latestTitle: String?
    let latestAge: String?
    let quota: ToolQuota?
    var activeItems: [BusyItem]? = nil
    var activities: [TaskActivity]? = nil
    var health: ToolHealth? = nil
    var capabilities: ToolCapabilities? = nil
    var latestSessionId: String? = nil
}

struct UsageEntry: Codable {
    let input: Int
    let output: Int
    let cache: Int
}

struct HeatDay: Codable {
    let date: String
    let total: Int
    let future: Bool
}

struct UsageRange: Codable {
    let tools: [String: UsageEntry]
    let models: [String: UsageEntry]?  // 分模型聚合（同名模型跨工具求和）；旧版 JSON 无此字段时为 nil
    let total: UsageEntry
}

struct UsageRequest: Codable {
    let id: String
    let tool: String
    let model: String
    let sessionId: String?
    let startedAt: TimeInterval?
    let firstTokenAt: TimeInterval?
    let finishedAt: TimeInterval
    let outputTokens: Int
    var metricKind: String? = nil

    var timeToFirstToken: TimeInterval? {
        guard let startedAt, let firstTokenAt,
            startedAt.isFinite, firstTokenAt.isFinite, finishedAt.isFinite,
            startedAt <= firstTokenAt, firstTokenAt <= finishedAt
        else { return nil }
        return firstTokenAt - startedAt
    }
    var generationDuration: TimeInterval? {
        guard let firstTokenAt, finishedAt > firstTokenAt else { return nil }
        return finishedAt - firstTokenAt
    }
    var averageDuration: TimeInterval? {
        guard let startedAt, finishedAt > startedAt else { return nil }
        return finishedAt - startedAt
    }
    var generationTps: Double? { generationDuration.map { Double(outputTokens) / $0 } }
    var averageTps: Double? { averageDuration.map { Double(outputTokens) / $0 } }
}

struct ModelUsageSpeed: Codable {
    let model: String
    let generationTps: Double?
    let averageTps: Double?
    let generationSamples: Int
    let averageSamples: Int
}

struct SessionUsageSpeed: Codable {
    let tool: String
    let sessionId: String
    let tps: Double?
    let metricKind: String
    let speedSamples: Int
    let firstTokenSeconds: Double?
    let firstTokenSamples: Int
    let requestCount: Int
    let latest: UsageRequest
}

struct UsageSpeedData: Codable {
    let recent: [UsageRequest]
    let models: [ModelUsageSpeed]
    var sessions: [SessionUsageSpeed]? = nil
}

struct UsageData: Codable {
    let date: String
    let tools: [String: UsageEntry]
    let models: [String: UsageEntry]?  // 今日分模型聚合；旧版 JSON 无此字段时为 nil
    let total: UsageEntry
    let heatmap: [HeatDay]?
    let heatmax: Int?
    let weekly: UsageRange?   // 近七日（含今日）；旧版 JSON 无此字段时为 nil
    let monthly: UsageRange?  // 近30日（含今日）
    let yearly: UsageRange?   // 今年 1 月 1 日至今日
    let dailyModels: [String: [String: UsageEntry]]?  // 逐日费用图表；旧版 JSON 为 nil
    var dailyToolModels: [String: [String: [String: UsageEntry]]]? = nil  // 分工具费用；旧版为 nil
    let speed: UsageSpeedData?  // 本机请求级速度；不参与多设备同步
}

struct CostEstimate: Codable {
    let amountUsd: Double
    let pricedTokens: Int
    let totalTokens: Int
    let byModelUsd: [String: Double]
    let unpricedModels: [String]
}

struct CostDay: Codable {
    let date: String
    let estimate: CostEstimate
}

struct CostPeriods: Codable {
    let today: CostEstimate
    let weekly: CostEstimate?
    let monthly: CostEstimate?
    let yearly: CostEstimate?
    let daily: [CostDay]?
    var todayByTool: [String: CostEstimate]? = nil
    var weeklyByTool: [String: CostEstimate]? = nil
    var monthlyByTool: [String: CostEstimate]? = nil
    var yearlyByTool: [String: CostEstimate]? = nil
}

struct CostData: Codable {
    let source: String
    let priceUpdatedAt: TimeInterval
    let usdToCny: Double?
    let exchangeRateSource: String?
    let exchangeRateDate: String?
    let exchangeRateUpdatedAt: TimeInterval?
    let local: CostPeriods?
    let merged: CostPeriods?
}

struct UsageSyncSource: Codable {
    let device: String
    let name: String
    let updatedAt: TimeInterval
    let days: Int
}

struct UsageSyncStatus: Codable {
    let enabled: Bool
    let dir: String?
    let device: String
    let name: String
    let sources: [UsageSyncSource]?
}

struct StatusData: Codable {
    var collectedAt: TimeInterval? = nil
    let updatedAt: String
    let tools: [ToolStatus]
    let usage: UsageData?
    /// 合并同步目录所有设备后的用量/热力图；usage 恒为本机数据
    let usageMerged: UsageData?
    let sync: UsageSyncStatus?
    var cost: CostData? = nil
}

extension Notification.Name {
    static let statusUpdated = Notification.Name("statusUpdated")
}
