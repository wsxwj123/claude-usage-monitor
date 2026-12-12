// 接口桩：INTERFACE 3.8–3.9。
import Foundation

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
