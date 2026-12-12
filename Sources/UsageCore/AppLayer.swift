// 接口桩：INTERFACE 3.11–3.12（调度器与菜单栏模型，待实现）。
import Foundation
import Combine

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
