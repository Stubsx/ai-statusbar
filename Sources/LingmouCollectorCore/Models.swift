import Foundation

public struct BusyItem: Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subagent: Bool?

    public init(id: String, title: String, subagent: Bool? = nil) {
        self.id = id
        self.title = title
        self.subagent = subagent
    }
}

public struct QuotaComponent: Codable, Hashable, Sendable {
    public let key: String
    public let label: String
    public let usedPercent: Double

    public init(key: String, label: String, usedPercent: Double) {
        self.key = key
        self.label = label
        self.usedPercent = usedPercent
    }
}

public struct QuotaWindow: Codable, Hashable, Sendable {
    public let kind: String
    public let label: String
    public let usedPercent: Double
    public let resetsAt: Int
    public let windowMinutes: Int?
    public let components: [QuotaComponent]?

    public init(
        kind: String,
        label: String,
        usedPercent: Double,
        resetsAt: Int,
        windowMinutes: Int? = nil,
        components: [QuotaComponent]? = nil
    ) {
        self.kind = kind
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
        self.components = components
    }
}

public struct ToolQuota: Codable, Hashable, Sendable {
    public var plan: String?
    public var windows: [QuotaWindow]
    public var updatedAt: Int
    public var notice: String?

    public init(plan: String?, windows: [QuotaWindow], updatedAt: Int, notice: String? = nil) {
        self.plan = plan
        self.windows = windows
        self.updatedAt = updatedAt
        self.notice = notice
    }
}

public struct ToolStatus: Codable, Hashable, Sendable {
    public let key: String
    public let letter: String
    public let name: String
    public let state: String
    public let busyCount: Int
    public let busyItems: [BusyItem]
    public let detail: String
    public let latestTitle: String?
    public let latestAge: String?
    public let quota: ToolQuota?
    public let activeItems: [BusyItem]?
    public let activities: [TaskActivity]?
    public let health: ToolHealth?
    public let capabilities: ToolCapabilities?
    public let latestSessionId: String?

    public init(
        key: String,
        letter: String,
        name: String,
        state: String,
        busyItems: [BusyItem],
        detail: String,
        latestTitle: String?,
        latestAge: String?,
        quota: ToolQuota?,
        activeItems: [BusyItem]? = nil,
        activities: [TaskActivity]? = nil,
        health: ToolHealth? = nil,
        capabilities: ToolCapabilities? = nil,
        latestSessionId: String? = nil
    ) {
        self.key = key
        self.letter = letter
        self.name = name
        self.state = state
        self.busyCount = busyItems.count
        self.busyItems = Array(busyItems.prefix(5))
        self.detail = detail
        self.latestTitle = latestTitle
        self.latestAge = latestAge
        self.quota = quota
        self.activeItems = activeItems
        self.activities = activities
        self.health = health
        self.capabilities = capabilities
        self.latestSessionId = latestSessionId
    }
}

public struct UsageEntry: Codable, Hashable, Sendable {
    public var input: Int
    public var output: Int
    public var cache: Int

    public init(input: Int = 0, output: Int = 0, cache: Int = 0) {
        self.input = input
        self.output = output
        self.cache = cache
    }

    mutating func add(_ other: UsageEntry) {
        input += other.input
        output += other.output
        cache += other.cache
    }
}

public struct HeatDay: Codable, Hashable, Sendable {
    public let date: String
    public let total: Int
    public let future: Bool

    public init(date: String, total: Int, future: Bool) {
        self.date = date
        self.total = total
        self.future = future
    }
}

/// 选定时间范围的分工具用量聚合（窗口含今日）。
public struct UsageRange: Codable, Hashable, Sendable {
    public let tools: [String: UsageEntry]
    /// 分模型聚合：与 tools 同窗口，同名模型跨工具求和；旧版 JSON 无此字段时为 nil
    public let models: [String: UsageEntry]?
    public let total: UsageEntry

    public init(
        tools: [String: UsageEntry], total: UsageEntry, models: [String: UsageEntry]? = nil
    ) {
        self.tools = tools
        self.models = models
        self.total = total
    }
}

public struct UsageData: Codable, Hashable, Sendable {
    public let date: String
    public let tools: [String: UsageEntry]
    /// 今日分模型聚合；旧版 JSON 无此字段时为 nil
    public let models: [String: UsageEntry]?
    public let total: UsageEntry
    public let heatmap: [HeatDay]?
    public let heatmax: Int?
    /// 近七日（含今日）聚合
    public let weekly: UsageRange?
    /// 近30日（含今日）聚合
    public let monthly: UsageRange?
    /// 本地自然年 1 月 1 日至今日（含）
    public let yearly: UsageRange?
    /// 每日分模型用量，供逐日费用图表；旧版 JSON 无此字段时为 nil
    public let dailyModels: [String: [String: UsageEntry]]?
    /// 每日工具+模型交叉用量，供分工具费用估算；旧版 JSON 无此字段时为 nil
    public let dailyToolModels: [String: [String: [String: UsageEntry]]]?
    /// 本机请求级速度；不参与多设备同步，旧版 JSON 无此字段时为 nil
    public let speed: UsageSpeedData?

    public init(
        date: String,
        tools: [String: UsageEntry],
        total: UsageEntry,
        heatmap: [HeatDay]?,
        heatmax: Int?,
        models: [String: UsageEntry]? = nil,
        weekly: UsageRange? = nil,
        monthly: UsageRange? = nil,
        yearly: UsageRange? = nil,
        dailyModels: [String: [String: UsageEntry]]? = nil,
        dailyToolModels: [String: [String: [String: UsageEntry]]]? = nil,
        speed: UsageSpeedData? = nil
    ) {
        self.date = date
        self.tools = tools
        self.models = models
        self.total = total
        self.heatmap = heatmap
        self.heatmax = heatmax
        self.weekly = weekly
        self.monthly = monthly
        self.yearly = yearly
        self.dailyModels = dailyModels
        self.dailyToolModels = dailyToolModels
        self.speed = speed
    }
}

/// At current public API prices, in USD. Unpriced models are excluded from amountUsd.
public struct CostEstimate: Codable, Hashable, Sendable {
    public let amountUsd: Double
    public let pricedTokens: Int
    public let totalTokens: Int
    public let byModelUsd: [String: Double]
    public let unpricedModels: [String]
}

public struct CostDay: Codable, Hashable, Sendable {
    public let date: String
    public let estimate: CostEstimate
}

public struct CostPeriods: Codable, Hashable, Sendable {
    public let today: CostEstimate
    public let weekly: CostEstimate?
    public let monthly: CostEstimate?
    public let yearly: CostEstimate?
    public let daily: [CostDay]?
    public let todayByTool: [String: CostEstimate]?
    public let weeklyByTool: [String: CostEstimate]?
    public let monthlyByTool: [String: CostEstimate]?
    public let yearlyByTool: [String: CostEstimate]?

    public init(
        today: CostEstimate, weekly: CostEstimate? = nil, monthly: CostEstimate? = nil,
        yearly: CostEstimate? = nil, daily: [CostDay]? = nil, todayByTool: [String: CostEstimate]? = nil,
        weeklyByTool: [String: CostEstimate]? = nil, monthlyByTool: [String: CostEstimate]? = nil,
        yearlyByTool: [String: CostEstimate]? = nil
    ) {
        self.today = today
        self.weekly = weekly
        self.monthly = monthly
        self.yearly = yearly
        self.daily = daily
        self.todayByTool = todayByTool
        self.weeklyByTool = weeklyByTool
        self.monthlyByTool = monthlyByTool
        self.yearlyByTool = yearlyByTool
    }
}

public struct CostData: Codable, Hashable, Sendable {
    public let source: String
    public let priceUpdatedAt: TimeInterval
    public let usdToCny: Double?
    public let exchangeRateSource: String?
    public let exchangeRateDate: String?
    public let exchangeRateUpdatedAt: TimeInterval?
    public let local: CostPeriods?
    public let merged: CostPeriods?
}

/// 用量同步文件中的一行：某设备某天某工具某模型的 token 计数。
public struct UsageSyncDay: Codable, Hashable, Sendable {
    public let date: String
    public let tool: String
    /// 旧版同步文件无此字段，解码时回退为空串（归入"未知模型"桶）
    public let model: String
    public let input: Int
    public let output: Int
    public let cache: Int

    public init(
        date: String, tool: String, model: String = "", input: Int, output: Int, cache: Int
    ) {
        self.date = date
        self.tool = tool
        self.model = model
        self.input = input
        self.output = output
        self.cache = cache
    }

    private enum CodingKeys: String, CodingKey {
        case date, tool, model, input, output, cache
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        tool = try container.decode(String.self, forKey: .tool)
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        input = try container.decode(Int.self, forKey: .input)
        output = try container.decode(Int.self, forKey: .output)
        cache = try container.decode(Int.self, forKey: .cache)
    }
}

/// 用量同步来源：一台已导出到同步目录的设备。
public struct UsageSyncSource: Codable, Hashable, Sendable {
    public let device: String
    public let name: String
    public let updatedAt: TimeInterval
    public let days: Int

    public init(device: String, name: String, updatedAt: TimeInterval, days: Int) {
        self.device = device
        self.name = name
        self.updatedAt = updatedAt
        self.days = days
    }
}

/// 用量同步状态：开关、目录与当前可见的设备来源。
public struct UsageSyncStatus: Codable, Hashable, Sendable {
    public let enabled: Bool
    public let dir: String?
    public let device: String
    public let name: String
    public let sources: [UsageSyncSource]

    public init(
        enabled: Bool, dir: String?, device: String, name: String, sources: [UsageSyncSource]
    ) {
        self.enabled = enabled
        self.dir = dir
        self.device = device
        self.name = name
        self.sources = sources
    }
}

public struct StatusData: Codable, Hashable, Sendable {
    public let collectedAt: TimeInterval?
    public let updatedAt: String
    public let tools: [ToolStatus]
    public let usage: UsageData?
    /// 合并同步目录中所有设备后的用量/热力图；usage 恒为本机数据，前端按需选择展示
    public let usageMerged: UsageData?
    public let sync: UsageSyncStatus?
    public let cost: CostData?

    public init(
        updatedAt: String,
        tools: [ToolStatus],
        usage: UsageData?,
        usageMerged: UsageData? = nil,
        sync: UsageSyncStatus? = nil,
        cost: CostData? = nil,
        collectedAt: TimeInterval? = nil
    ) {
        self.updatedAt = updatedAt
        self.tools = tools
        self.usage = usage
        self.usageMerged = usageMerged
        self.sync = sync
        self.cost = cost
        self.collectedAt = collectedAt
    }
}

struct LatestItem: Sendable {
    let title: String
    let timestamp: TimeInterval
    var sessionId: String? = nil
}

struct RawToolState: Sendable {
    var processOn = false
    var busy: [BusyItem] = []
    var latest: LatestItem?
    var activity: TimeInterval = 0
    var detail = "无进程"
    var activities: [TaskActivity] = []
    var sourceError: String?
}
