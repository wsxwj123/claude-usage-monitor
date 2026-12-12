// 接口桩：INTERFACE 3.5。
import Foundation

public enum ClaudeUsageParser {
    public static func parse(_ data: Data) -> Result<[QuotaWindow], AgentIssue> { fatalError("未实现") }
}

public enum ClaudeDesktopCache {
    public static let headerSize = 24
    public static let maxEntryBytes = 524_288
    public static let maxScannedEntries = 400
    public static let maxKeyBytes = 8_192
    public static let maxDecompressedBytes = 262_144

    public struct Entry: Equatable, Sendable {
        public let organizationID: String
        public let body: Data
        public let date: Date?
    }
    public static func cacheKey(inEntry bytes: Data) -> String? { fatalError("未实现") }
    public static func usageOrganization(inKey key: String) -> String? { fatalError("未实现") }
    public static func parseEntry(_ bytes: Data) -> Entry? { fatalError("未实现") }
    public static func scan(directory: URL, organizationID: String) -> DesktopCacheScan { fatalError("未实现") }
}

public enum DesktopCacheMiss: String, Equatable, Sendable {
    case noOrganization, directoryUnavailable, noUsageEntry, unparseable
}
public enum DesktopCacheScan: Equatable, Sendable {
    case found(AgentReading)
    case miss(DesktopCacheMiss)
}

public struct ClaudeOAuthCredential: Equatable, Sendable, CustomStringConvertible {
    public let accessToken: String
    public let expiresAt: Date?
    public init(accessToken: String, expiresAt: Date?) { fatalError("未实现") }
    public var description: String { fatalError("未实现") }
}

public enum KeychainLookup: Equatable, Sendable { case found(Data), notFound, failed }
public typealias KeychainReader = @Sendable (_ service: String) async -> KeychainLookup

public enum ClaudeJSONOrganization: Equatable, Sendable { case found(String), absent, unreadable }

public final class ClaudeOrganizationCache: @unchecked Sendable {
    public init(fileURL: URL) { fatalError("未实现") }
    public func current() -> String? { fatalError("未实现") }
}

public enum ClaudeCredentials {
    public static let baseService = "Claude Code-credentials"
    public static func keychainServices(homeDirectory: URL) -> [String] { fatalError("未实现") }
    public static func organizationID(fromClaudeJSON data: Data) -> ClaudeJSONOrganization { fatalError("未实现") }
    public static func parse(keychainPayload data: Data) -> ClaudeOAuthCredential? { fatalError("未实现") }
    public static func select(_ candidates: [ClaudeOAuthCredential], now: Date) -> Result<ClaudeOAuthCredential, AgentIssue> { fatalError("未实现") }
    public static let liveKeychainReader: KeychainReader = { _ in fatalError("未实现") }
}

public enum ClaudeProvider {
    public static let desktopFreshness: TimeInterval = 900
    public static let desktopFallbackFreshness: TimeInterval = 1800
    public static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    public static func resolve(desktop: DesktopCacheScan, context: FetchContext,
                               oauth: @Sendable () async -> Result<AgentReading, AgentIssue>) async -> FetchOutcome { fatalError("未实现") }
    public static func fetchOAuth(credential: ClaudeOAuthCredential, transport: HTTPTransport, now: Date) async -> Result<AgentReading, AgentIssue> { fatalError("未实现") }
    public static func makeFetcher(_ environment: ProviderEnvironment) -> AgentFetcher { fatalError("未实现") }
}
