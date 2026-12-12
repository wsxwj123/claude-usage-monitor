// 接口桩：INTERFACE 3.6–3.9。
import Foundation

public struct CodexCredential: Equatable, Sendable, CustomStringConvertible {
    public let accessToken: String
    public let accountID: String
    public let expiresAt: Date?
    public var description: String { fatalError("未实现") }
}
public enum CodexProvider {
    public static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    public static func parseAuth(_ data: Data) -> Result<CodexCredential, AgentIssue> { fatalError("未实现") }
    public static func jwtExpiry(_ jwt: String) -> Date? { fatalError("未实现") }
    public static func parseUsage(_ data: Data, now: Date) -> Result<[QuotaWindow], AgentIssue> { fatalError("未实现") }
    public static func fetchUsage(credential: CodexCredential, transport: HTTPTransport, now: Date) async -> Result<AgentReading, AgentIssue> { fatalError("未实现") }
    public static func makeFetcher(_ environment: ProviderEnvironment) -> AgentFetcher { fatalError("未实现") }
}

public struct DeepSeekCredentials: Equatable, Sendable, CustomStringConvertible {
    public let apiKey: String?
    public let platformToken: String?
    public var description: String { fatalError("未实现") }
}
public struct DeepSeekPlatformSummary: Equatable, Sendable {
    public let currency: String
    public let normalBalance: Double
    public let bonusBalance: Double
    public var balance: Double { fatalError("未实现") }
    public let totalCost: Double?
}
public enum DeepSeekProvider {
    public static let balanceURL = URL(string: "https://api.deepseek.com/user/balance")!
    public static let platformOrigin = "https://platform.deepseek.com"
    public static func parseCredentials(yaml: String) -> DeepSeekCredentials { fatalError("未实现") }
    public static func parseBalance(_ data: Data) -> Result<AccountBalance, AgentIssue> { fatalError("未实现") }
    public static func parsePlatformSummary(_ data: Data) -> Result<DeepSeekPlatformSummary, AgentIssue> { fatalError("未实现") }
    public static func parsePlatformAmount(_ data: Data) -> Result<TokenUsage, AgentIssue> { fatalError("未实现") }
    public static func usageRange(now: Date, timeZone: TimeZone) -> (start: Int, end: Int, tz: Int) { fatalError("未实现") }
    public static func fetch(credentials: DeepSeekCredentials, transport: HTTPTransport, context: FetchContext, timeZone: TimeZone) async -> FetchOutcome { fatalError("未实现") }
    public static func makeFetcher(_ environment: ProviderEnvironment) -> AgentFetcher { fatalError("未实现") }
}

public struct AntigravityEndpoint: Equatable, Sendable, CustomStringConvertible {
    public let pid: Int32
    public let httpPort: Int
    public let csrfToken: String
    public let modified: Date
    public var description: String { fatalError("未实现") }
}
public enum AntigravityProvider {
    public static let rpcPath = "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
    public static func parseHubFile(_ data: Data, modified: Date) -> AntigravityEndpoint? { fatalError("未实现") }
    public static func discover(daemonDirectory: URL, isAlive: (Int32) -> Bool) -> AntigravityEndpoint? { fatalError("未实现") }
    public static func parseQuota(_ data: Data) -> Result<[QuotaWindow], AgentIssue> { fatalError("未实现") }
    public static func fetchQuota(endpoint: AntigravityEndpoint, transport: HTTPTransport, now: Date) async -> Result<AgentReading, AgentIssue> { fatalError("未实现") }
    public static func liveIsAlive(_ pid: Int32) -> Bool { fatalError("未实现") }
    public static func makeFetcher(_ environment: ProviderEnvironment) -> AgentFetcher { fatalError("未实现") }
}

public struct ProviderEnvironment: Sendable {
    public var homeDirectory: URL
    public var transport: HTTPTransport
    public var keychain: KeychainReader
    public var isAntigravityProcessAlive: @Sendable (Int32) -> Bool
    public var timeZone: TimeZone
    public init(homeDirectory: URL, transport: @escaping HTTPTransport, keychain: @escaping KeychainReader,
                isAntigravityProcessAlive: @escaping @Sendable (Int32) -> Bool, timeZone: TimeZone) { fatalError("未实现") }
    public static func live() -> ProviderEnvironment { fatalError("未实现") }
}
public typealias KeychainItemProbe = @Sendable (_ service: String) -> Bool?
public enum Providers {
    public static func makeFetchers(_ environment: ProviderEnvironment) -> [AgentID: AgentFetcher] { fatalError("未实现") }
    public static func detectLoggedIn(homeDirectory: URL, fileExists: (String) -> Bool, keychainItemExists: KeychainItemProbe) -> Set<AgentID> { fatalError("未实现") }
    public static let liveKeychainItemProbe: KeychainItemProbe = { _ in fatalError("未实现") }
}
