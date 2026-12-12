// 接口桩：INTERFACE 3.10–3.13。
import Foundation
import Combine

public struct AppSettings: Codable, Equatable, Sendable {
    public static let minimumRefreshInterval = 180
    public static let refreshIntervalOptions = [180, 300, 600]
    public var refreshIntervalSeconds: Int = 180
    public var menubarAgent: AgentID = .claude
    public var enabledAgents: Set<AgentID> = []
    public var menubarWindows: [String: String] = [:]
    public init() { fatalError("未实现") }
    public func menubarWindow(for agent: AgentID) -> String { fatalError("未实现") }
    public static func defaultMenubarWindow(for agent: AgentID) -> String { fatalError("未实现") }
}
extension AppSettings {
    public init(from decoder: Decoder) throws { fatalError("未实现") }
}

@MainActor public final class SettingsStore: ObservableObject {
    public static let key = "AppSettings.v2"
    public static let legacyKey = "AppSettings.v1"
    @Published public var settings: AppSettings
    public init(defaults: UserDefaults, detectLoggedIn: () -> Set<AgentID>) { fatalError("未实现") }
}

public enum SettingsMigration {
    public static func fromV1(_ data: Data, detected: Set<AgentID>) -> AppSettings? { fatalError("未实现") }
    public static func firstLaunch(detected: Set<AgentID>) -> AppSettings { fatalError("未实现") }
}

@MainActor public final class UsageStore: ObservableObject {
    public static let successTTL: TimeInterval = 120
    @Published public private(set) var states: [AgentID: AgentState]
    @Published public private(set) var refreshing: Set<AgentID>
    public init(defaults: UserDefaults, fetchers: [AgentID: AgentFetcher], enabledAgents: Set<AgentID>,
                now: @escaping @Sendable () -> Date = { Date() }) { fatalError("未实现") }
    public var enabledAgents: Set<AgentID> { fatalError("未实现") }
    public func setEnabledAgents(_ agents: Set<AgentID>) { fatalError("未实现") }
    public func refresh(force: Bool, only: Set<AgentID>? = nil) async { fatalError("未实现") }
    public func startAutoRefresh(intervalSeconds: Int) { fatalError("未实现") }
    public func stopAutoRefresh() { fatalError("未实现") }
}

public struct MenubarCell: Equatable, Sendable {
    public let label: String
    public let value: String
    public let percent: Int?
    public let isAlert: Bool
}
public struct MenubarModel: Equatable, Sendable {
    public let cells: [MenubarCell]
    public let dimmed: Bool
}
public struct MenubarWindowOption: Equatable, Sendable { public let id: String; public let title: String }

public enum Menubar {
    public static func effectiveAgent(settings: AppSettings) -> AgentID? { fatalError("未实现") }
    public static func windowOptions(for agent: AgentID, reading: AgentReading?, current: String) -> [MenubarWindowOption] { fatalError("未实现") }
    public static func model(settings: AppSettings, states: [AgentID: AgentState]) -> MenubarModel { fatalError("未实现") }
}

public enum LegacyMigration {
    public static let snapshotKey = "UsageStore.cachedUsage.v1"
    public static let lastUpdatedKey = "UsageStore.lastUpdated.v1"
    public static func claudeState(fromV1Snapshot data: Data, lastUpdated: Date?, now: Date) -> AgentState? { fatalError("未实现") }
    public static func migrateUsageCache(defaults: UserDefaults, now: Date) { fatalError("未实现") }
}
public enum LegacyHTTPCachePurge {
    public static let doneKey = "Migration.legacyHTTPCachePurged.v1"
    public static func targets(libraryDirectory: URL, bundleID: String) -> [URL] { fatalError("未实现") }
    public static func run(libraryDirectory: URL, bundleID: String?, defaults: UserDefaults, fileManager: FileManager) -> [URL] { fatalError("未实现") }
}
