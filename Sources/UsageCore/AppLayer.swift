// 接口桩：INTERFACE 3.11（调度器，待实现）。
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
