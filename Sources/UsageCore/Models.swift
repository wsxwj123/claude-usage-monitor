// 接口桩：按 .devflow/INTERFACE.md 3.1、3.2 声明。函数体一律 fatalError，开发阶段替换为真实实现。
import Foundation

public enum AgentID: String, Codable, CaseIterable, Sendable {
    case claude, codex, deepseek, antigravity
    public var info: AgentInfo { fatalError("未实现") }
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
    public var usesNetwork: Bool { fatalError("未实现") }
    public var displayName: String { fatalError("未实现") }
}

public struct QuotaWindow: Codable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var shortLabel: String
    public var usedPercent: Int
    public var resetsAt: Date?
    public var notStarted: Bool
    public init(id: String, label: String, shortLabel: String, usedPercent: Int, resetsAt: Date?, notStarted: Bool) {
        fatalError("未实现")
    }
}
extension QuotaWindow {
    public init(from decoder: Decoder) throws { fatalError("未实现") }
}

public struct AccountBalance: Codable, Equatable, Sendable {
    public var currency: String
    public var total: Double
    public var toppedUp: Double?
    public var granted: Double?
    public var isAvailable: Bool
    public var isInsufficient: Bool { fatalError("未实现") }
}
extension AccountBalance {
    public init(from decoder: Decoder) throws { fatalError("未实现") }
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
    public init(from decoder: Decoder) throws { fatalError("未实现") }
}

public struct AgentReading: Codable, Equatable, Sendable {
    public var windows: [QuotaWindow]
    public var balance: AccountBalance?
    public var platform: DeepSeekPlatformStats?
    public var source: DataSource
    public var dataTime: Date
}
extension AgentReading {
    public init(from decoder: Decoder) throws { fatalError("未实现") }
}

public struct BackoffState: Codable, Equatable, Sendable {
    public var consecutive429: Int = 0
    public var until: Date? = nil
    public static func delay(afterConsecutive n: Int, retryAfter: Int?) -> TimeInterval { fatalError("未实现") }
}

public struct AgentState: Codable, Equatable, Sendable {
    public var reading: AgentReading?
    public var issue: AgentIssue?
    public var lastSuccess: Date?
    public var lastAttempt: Date?
    public var backoff: BackoffState
    public init() { fatalError("未实现") }
    public static func storageKey(_ agent: AgentID) -> String { fatalError("未实现") }
}
extension AgentState {
    public init(from decoder: Decoder) throws { fatalError("未实现") }
}

public struct FetchContext: Sendable {
    public var now: Date
    public var previous: AgentReading?
    public var backoffUntil: Date?
    public var networkAllowed: Bool { fatalError("未实现") }
    public init(now: Date, previous: AgentReading?, backoffUntil: Date?) { fatalError("未实现") }
}

public struct FetchOutcome: Equatable, Sendable {
    public var reading: AgentReading?
    public var issue: AgentIssue?
    public init(reading: AgentReading?, issue: AgentIssue?) { fatalError("未实现") }
}

public typealias AgentFetcher = @Sendable (FetchContext) async -> FetchOutcome

// INTERFACE 3.2 未写 Error 一致性，但 Result<_, AgentIssue> 要求 Failure: Error，桩补上（已在测试报告中列为接口问题）。
public enum AgentIssue: Codable, Equatable, Sendable, Error {
    case notLoggedIn
    case credentialUnreadable
    case credentialExpired
    case unauthorized
    case rateLimited(retryAfter: Int?)
    case backoff(until: Date)
    case notRunning
    case network(code: Int)
    case httpStatus(Int)
    case serviceError(code: Int)
    case unparseable
    public func message(agent: AgentID, now: Date) -> String { fatalError("未实现") }
    public var isDegraded: Bool { fatalError("未实现") }
}
