// 公共模型（INTERFACE 3.1）：四家 agent 共用的读数、状态、退避与取数上下文。
// 持久化模型的容错解码一律写在 extension 中，类型主体保留合成的逐成员 init。
import Foundation

public enum AgentID: String, Codable, CaseIterable, Sendable {
    case claude, codex, deepseek, antigravity      // allCases 顺序即默认顺序；面板与设置页按 AppSettings.agentOrder 排列（3.10、3.17）

    public var info: AgentInfo {
        switch self {
        case .claude:
            return AgentInfo(displayName: "Claude", menubarTag: "CL", prefixesMenubarLabel: false,
                             loginHint: "请在 Claude Code 中登录", renewHint: "运行一次 Claude Code 即可自动续期")
        case .codex:
            return AgentInfo(displayName: "Codex", menubarTag: "CX", prefixesMenubarLabel: true,
                             loginHint: "请在 Codex 中用 ChatGPT 账号登录", renewHint: "打开 Codex（App 或运行 codex）一次即可续期")
        case .deepseek:
            return AgentInfo(displayName: "DeepSeek", menubarTag: "DS", prefixesMenubarLabel: true,
                             loginHint: "请在 DeepSeek Harness 中登录", renewHint: "请在 DeepSeek Harness 中重新登录")
        case .antigravity:
            // 本 app 不读 Antigravity 的任何凭证，该家不会产生 .notLoggedIn，故无登录提示
            return AgentInfo(displayName: "Antigravity", menubarTag: "AG", prefixesMenubarLabel: true,
                             loginHint: nil, renewHint: "重新打开 Antigravity 即可恢复")
        }
    }
}

public struct AgentInfo: Equatable, Sendable {
    public let displayName: String
    public let menubarTag: String
    public let prefixesMenubarLabel: Bool
    public let loginHint: String?
    public let renewHint: String
}

public enum DataSource: String, Codable, Sendable {
    case claudeDesktopCache, claudeOAuth, codexAPI, deepseekAPI, antigravityLocal

    public var usesNetwork: Bool { self != .claudeDesktopCache }

    public var displayName: String {
        switch self {
        case .claudeDesktopCache: return "Claude 桌面版缓存"
        case .claudeOAuth: return "OAuth 接口"
        case .codexAPI: return "Codex 接口"
        case .deepseekAPI: return "DeepSeek 接口"
        case .antigravityLocal: return "Antigravity 本机服务"
        }
    }
}

public struct QuotaWindow: Codable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var shortLabel: String
    public var usedPercent: Int
    public var resetsAt: Date?
    public var notStarted: Bool

    public init(id: String, label: String, shortLabel: String, usedPercent: Int, resetsAt: Date?, notStarted: Bool) {
        self.id = id
        self.label = Self.truncated(label, limit: 24)
        self.shortLabel = Self.truncated(shortLabel, limit: 8)
        self.usedPercent = usedPercent
        // 尚未开始计时的窗口没有重置时间
        self.resetsAt = notStarted ? nil : resetsAt
        self.notStarted = notStarted
    }

    /// 超过 limit 个 Character 时取前 limit−1 个加省略号；按 Character 计数，不拆开 emoji 与组合字符。
    private static func truncated(_ text: String, limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }
}
extension QuotaWindow {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let label = container.lenient(String.self, .label) ?? id
        self.init(id: id,
                  label: label,
                  shortLabel: container.lenient(String.self, .shortLabel) ?? label,
                  usedPercent: container.lenient(Int.self, .usedPercent) ?? 0,
                  resetsAt: container.lenient(Date.self, .resetsAt),
                  notStarted: container.lenient(Bool.self, .notStarted) ?? false)
    }
}

public struct AccountBalance: Codable, Equatable, Sendable {
    public var currency: String
    public var total: Double
    public var toppedUp: Double?
    public var granted: Double?
    public var isAvailable: Bool
    public var isInsufficient: Bool { !isAvailable || total <= 0 }
}
extension AccountBalance {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(currency: container.lenient(String.self, .currency) ?? "",
                  total: container.lenient(Double.self, .total) ?? 0,
                  toppedUp: container.lenient(Double.self, .toppedUp),
                  granted: container.lenient(Double.self, .granted),
                  isAvailable: container.lenient(Bool.self, .isAvailable) ?? false)
    }
}

public struct TokenUsage: Codable, Equatable, Sendable {
    public var cacheHitTokens: Int, cacheMissTokens: Int, outputTokens: Int, requests: Int
}

public struct DeepSeekPlatformStats: Codable, Equatable, Sendable {
    public var currency: String?
    public var totalCost: Double?
    public var last30Days: TokenUsage?
    public var issue: AgentIssue?
}
extension DeepSeekPlatformStats {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(currency: container.lenient(String.self, .currency),
                  totalCost: container.lenient(Double.self, .totalCost),
                  last30Days: container.lenient(TokenUsage.self, .last30Days),
                  issue: container.lenient(AgentIssue.self, .issue))
    }
}

public struct AgentReading: Codable, Equatable, Sendable {
    public var windows: [QuotaWindow]
    public var balance: AccountBalance?
    public var platform: DeepSeekPlatformStats?
    public var source: DataSource
    public var dataTime: Date
}
extension AgentReading {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // source 与 dataTime 是必需字段：缺失或非法时整个读数解码失败，由上一层当作 nil
        let source = try container.decode(DataSource.self, forKey: .source)
        let dataTime = try container.decode(Date.self, forKey: .dataTime)
        // windows 逐项解码：单个窗口非法只丢弃该项
        let windows = container.lenient([LossyElement<QuotaWindow>].self, .windows)?.compactMap(\.value) ?? []
        self.init(windows: windows,
                  balance: container.lenient(AccountBalance.self, .balance),
                  platform: container.lenient(DeepSeekPlatformStats.self, .platform),
                  source: source,
                  dataTime: dataTime)
    }
}

public struct BackoffState: Codable, Equatable, Sendable {
    public var consecutive429: Int = 0
    public var until: Date? = nil

    public static func delay(afterConsecutive n: Int, retryAfter: Int?) -> TimeInterval {
        guard n >= 1 else { return 0 }
        // 180×2^(n−1) 在 n ≥ 4 时已超过上限 900，直接取上限，避免大 n 时移位溢出
        let base = n >= 4 ? 900 : min(180 << (n - 1), 900)
        let serverHint = min(max(retryAfter ?? 0, 0), 3600)
        return TimeInterval(max(base, serverHint))
    }
}
extension BackoffState {
    // 字段各自容错：计数缺失时仍保留截止时间，避免丢掉尚未到期的退避
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(consecutive429: container.lenient(Int.self, .consecutive429) ?? 0,
                  until: container.lenient(Date.self, .until))
    }
}

public struct AgentState: Codable, Equatable, Sendable {
    public var reading: AgentReading?
    public var issue: AgentIssue?
    public var lastSuccess: Date?
    public var lastAttempt: Date?
    public var backoff: BackoffState

    public init() {
        reading = nil
        issue = nil
        lastSuccess = nil
        lastAttempt = nil
        backoff = BackoffState()
    }

    public static func storageKey(_ agent: AgentID) -> String { "AgentState.v2.\(agent.rawValue)" }
}
extension AgentState {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        reading = container.lenient(AgentReading.self, .reading)
        // 未知的问题类型（新版本写入、旧版本读取）按健康处理
        issue = container.lenient(AgentIssue.self, .issue)
        lastSuccess = container.lenient(Date.self, .lastSuccess)
        lastAttempt = container.lenient(Date.self, .lastAttempt)
        backoff = container.lenient(BackoffState.self, .backoff) ?? BackoffState()
    }
}

public struct FetchContext: Sendable {
    public var now: Date
    public var previous: AgentReading?
    public var backoffUntil: Date?
    public var networkAllowed: Bool { backoffUntil == nil }

    public init(now: Date, previous: AgentReading?, backoffUntil: Date?) {
        self.now = now
        self.previous = previous
        self.backoffUntil = backoffUntil
    }
}

public struct FetchOutcome: Equatable, Sendable {
    public var reading: AgentReading?
    public var issue: AgentIssue?

    public init(reading: AgentReading?, issue: AgentIssue?) {
        self.reading = reading
        self.issue = issue
    }
}

public typealias AgentFetcher = @Sendable (FetchContext) async -> FetchOutcome

extension KeyedDecodingContainer {
    /// 容错取值：键缺失、值为 null 或类型不符都返回 nil，由调用处给默认值。
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

/// 数组逐项容错解码用的包装：自身解码从不失败，所以无键容器总会前进到下一项。
struct LossyElement<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}
