// 接口桩：INTERFACE 3.9。
import Foundation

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
