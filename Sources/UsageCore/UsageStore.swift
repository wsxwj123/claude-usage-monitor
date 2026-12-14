// 刷新调度（INTERFACE 3.11）：各家并发取数、互不拖累；重入保护、TTL、限流退避、关闭时取消、按家分键持久化、自动刷新循环。
import Foundation
import Combine

@MainActor public final class UsageStore: ObservableObject {
    /// 非强制刷新的防抖：小于最小自动刷新间隔（180 秒），不会挡住定时刷新，只抑制反复开关面板带来的重复请求。
    public static let successTTL: TimeInterval = 120

    @Published public private(set) var states: [AgentID: AgentState]
    @Published public private(set) var refreshing: Set<AgentID>
    /// 启用集合的副本；以设置为准，由 app 层在设置变化时经 setEnabledAgents 同步。
    public private(set) var enabledAgents: Set<AgentID>

    private let defaults: UserDefaults
    private let fetchers: [AgentID: AgentFetcher]
    private let now: @Sendable () -> Date
    private var fetchTasks: [AgentID: Task<Void, Never>] = [:]
    /// 每家的代次号：关闭一次加一。取数结果返回时代次号与发起时不同，说明期间被关闭过（含关后又开），结果作废。
    private var generations: [AgentID: Int] = [:]
    private var autoRefreshTask: Task<Void, Never>?

    public init(defaults: UserDefaults, fetchers: [AgentID: AgentFetcher], enabledAgents: Set<AgentID>,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.fetchers = fetchers
        self.now = now
        self.enabledAgents = enabledAgents
        var loaded: [AgentID: AgentState] = [:]
        for agent in AgentID.allCases where enabledAgents.contains(agent) {
            loaded[agent] = Self.loadState(agent, from: defaults)
        }
        states = loaded
        refreshing = []
        // 上次运行后被关闭的家（或旧版本留下的键）：数值不保留，未到期的退避保留
        for agent in AgentID.allCases where !enabledAgents.contains(agent) && defaults.object(forKey: AgentState.storageKey(agent)) != nil {
            persistDisabled(agent, backoff: Self.loadState(agent, from: defaults).backoff)
        }
    }

    /// 本方法不发起刷新；新开启的家由调用方随后 refresh(force: true, only:)。
    public func setEnabledAgents(_ agents: Set<AgentID>) {
        let previous = enabledAgents
        enabledAgents = agents
        for agent in AgentID.allCases {
            if previous.contains(agent), !agents.contains(agent) {
                fetchTasks.removeValue(forKey: agent)?.cancel()
                generations[agent, default: 0] += 1
                refreshing.remove(agent)
                // 关闭只清数值：退避保留到期，防止"先关再开"绕过限流
                persistDisabled(agent, backoff: states.removeValue(forKey: agent)?.backoff ?? BackoffState())
            } else if agents.contains(agent), !previous.contains(agent) {
                // 可能只含退避；不回写存储键
                states[agent] = Self.loadState(agent, from: defaults)
            }
        }
    }

    public func refresh(force: Bool, only: Set<AgentID>? = nil) async {
        let startedAt = now()
        // 名单在第一次挂起之前确定并登记，重叠的调用（定时、手动、打开面板）不会让同一家并发两个请求
        let due = AgentID.allCases.filter { agent in
            guard enabledAgents.contains(agent), fetchers[agent] != nil, !refreshing.contains(agent),
                  only?.contains(agent) ?? true else { return false }
            guard !force, let lastSuccess = states[agent]?.lastSuccess else { return true }
            return startedAt.timeIntervalSince(lastSuccess) >= Self.successTTL
        }
        guard !due.isEmpty else { return }
        refreshing.formUnion(due)

        var launched: [Task<Void, Never>] = []
        for agent in due {
            guard let fetcher = fetchers[agent] else { continue }
            let state = states[agent] ?? AgentState()
            let generation = generations[agent, default: 0]
            // 强制刷新同样不绕过退避：429 是账号级配额，连点刷新只会把限流窗口越拖越长
            let backoffUntil = state.backoff.until.flatMap { startedAt < $0 ? $0 : nil }
            let context = FetchContext(now: startedAt, previous: state.reading, backoffUntil: backoffUntil)
            // 每家一个独立任务：可单独取消，完成即应用，不等其他家
            let task = Task { [weak self] in
                let outcome = await fetcher(context)
                self?.finish(agent, generation: generation, outcome: Task.isCancelled ? nil : outcome)
            }
            fetchTasks[agent] = task
            launched.append(task)
        }
        for task in launched { await task.value }
    }

    public func startAutoRefresh(intervalSeconds: Int) {
        startAutoRefresh(every: .seconds(max(AppSettings.minimumRefreshInterval, intervalSeconds)))
    }

    /// 间隔下限由公开入口保证；本函数另供单测以短间隔验证循环本身，并可替换睡眠实现、等待返回的循环任务结束。
    @discardableResult
    func startAutoRefresh(every interval: Duration,
                          sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) -> Task<Void, Never> {
        autoRefreshTask?.cancel()
        let task = Task { @MainActor [weak self] in
            while true {
                // 睡眠被取消（停止或被新循环替换）即退出
                do { try await sleep(interval) } catch { return }
                // 定时器已到点后才到达的取消不会让睡眠抛错，须在此再查一次。
                // 本检查到 refresh 登记并发起取数之间没有挂起点，同在主 actor 上的停止或替换无法插入其间
                guard !Task.isCancelled, let store = self else { return }
                // 定时刷新不强制：受 TTL 与退避约束
                await store.refresh(force: false)
            }
        }
        autoRefreshTask = task
        return task
    }

    public func stopAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }

    /// outcome 为 nil 表示任务已被取消。
    private func finish(_ agent: AgentID, generation: Int, outcome: FetchOutcome?) {
        // 迟到的旧任务：结果丢弃，也不得移除重开后新一轮的登记
        guard generations[agent, default: 0] == generation else { return }
        if let outcome { apply(outcome, to: agent) }
        refreshing.remove(agent)
        fetchTasks[agent] = nil
    }

    private func apply(_ outcome: FetchOutcome, to agent: AgentID) {
        let appliedAt = now()
        var state = states[agent] ?? AgentState()
        // 失败时 reading 为 nil：保留上次数值
        if let reading = outcome.reading { state.reading = reading }
        state.issue = outcome.issue
        state.lastAttempt = appliedAt
        if outcome.issue == nil { state.lastSuccess = appliedAt }

        if case .rateLimited(let retryAfter) = outcome.issue {
            state.backoff.consecutive429 += 1
            state.backoff.until = appliedAt.addingTimeInterval(
                BackoffState.delay(afterConsecutive: state.backoff.consecutive429, retryAfter: retryAfter))
        } else if outcome.issue == nil, outcome.reading?.source.usesNetwork == true {
            // 只有真正联网成功才清零：读本机桌面版缓存成功不说明接口已解除限流
            state.backoff = BackoffState()
        }
        states[agent] = state
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: AgentState.storageKey(agent))
        }
    }

    /// 关闭规则：退避未到期时把键改写为只含退避的状态，否则删除。
    private func persistDisabled(_ agent: AgentID, backoff: BackoffState) {
        let key = AgentState.storageKey(agent)
        var onlyBackoff = AgentState()
        onlyBackoff.backoff = backoff
        if let until = backoff.until, until > now(), let data = try? JSONEncoder().encode(onlyBackoff) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private static func loadState(_ agent: AgentID, from defaults: UserDefaults) -> AgentState {
        defaults.data(forKey: AgentState.storageKey(agent)).flatMap { try? JSONDecoder().decode(AgentState.self, from: $0) } ?? AgentState()
    }
}
