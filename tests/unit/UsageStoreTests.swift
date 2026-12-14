// 刷新调度白盒单测（INTERFACE 3.11）：自动刷新循环、关后又开时迟到任务与新任务的登记、关闭与启动时的存储键处理、
// 退避的各条分支。fetcher 为测试内闭包；只用随机名的 UserDefaults 套件，结束时清理；不发网络请求。
import Testing
import Foundation
@testable import UsageCore

private let referenceNow = Date(timeIntervalSince1970: 1_797_049_500)   // 2026-12-12T04:25:00Z

private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    @discardableResult func update<R>(_ body: (inout Value) -> R) -> R { lock.withLock { body(&value) } }
}

/// 关闭状态下 wait() 挂起，直到 open()；不响应任务取消，用来模拟被取消后仍迟迟才返回的取数。
private final class Gate: @unchecked Sendable {
    private let state = Box<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))
    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let alreadyOpen = state.update { s -> Bool in
                if s.isOpen { return true }
                s.waiters.append(continuation)
                return false
            }
            if alreadyOpen { continuation.resume() }
        }
    }
    func open() {
        let waiters = state.update { s -> [CheckedContinuation<Void, Never>] in
            s.isOpen = true
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

private struct TestSuite {
    let name = "test.\(UUID().uuidString)"
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: name)! }
    func remove() { defaults.removePersistentDomain(forName: name) }
    func storedState(_ agent: AgentID) -> AgentState? {
        defaults.data(forKey: AgentState.storageKey(agent)).flatMap { try? JSONDecoder().decode(AgentState.self, from: $0) }
    }
    func store(_ state: AgentState, for agent: AgentID) {
        defaults.set(try! JSONEncoder().encode(state), forKey: AgentState.storageKey(agent))
    }
}

private func reading(_ percent: Int, source: DataSource = .codexAPI, at time: Date = referenceNow) -> AgentReading {
    AgentReading(windows: [QuotaWindow(id: "w", label: "5h", shortLabel: "5h", usedPercent: percent, resetsAt: nil, notStarted: false)],
                 balance: nil, platform: nil, source: source, dataTime: time)
}
private func backoffOnly(_ consecutive: Int, until: Date) -> AgentState {
    var state = AgentState()
    state.backoff = BackoffState(consecutive429: consecutive, until: until)
    return state
}

@MainActor private func waitUntil(_ what: String, _ condition: @MainActor () -> Bool) async {
    for _ in 0..<500 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("等待超时：\(what)")
}

@Test(.timeLimit(.minutes(1))) @MainActor func autoRefreshLoopRunsUntilStoppedOrReplaced() async {
    let suite = TestSuite(); defer { suite.remove() }
    let clock = Box(referenceNow)
    let calls = Box(0)
    let fetcher: AgentFetcher = { _ in
        calls.update { $0 += 1 }
        return FetchOutcome(reading: reading(1), issue: nil)
    }
    let store = UsageStore(defaults: suite.defaults, fetchers: [.codex: fetcher], enabledAgents: [.codex], now: { clock.get() })

    store.startAutoRefresh(every: .milliseconds(15))
    // 每次轮询把时间拨快 200 秒，越过 120 秒的防抖，下一轮非强制刷新才会再取数
    await waitUntil("循环至少刷新三轮") { clock.update { $0 += 200 }; return calls.get() >= 3 }
    #expect(store.states[.codex]?.lastSuccess != nil)

    store.stopAutoRefresh()
    await waitUntil("进行中的一轮结束") { store.refreshing.isEmpty }
    let afterStop = calls.get()
    try? await Task.sleep(for: .milliseconds(150))
    #expect(calls.get() == afterStop, "停止后不再刷新")

    // 重复调用替换旧循环：旧的 15 毫秒循环若未被取消，会继续取数
    store.startAutoRefresh(every: .milliseconds(15))
    store.startAutoRefresh(every: .seconds(3600))
    try? await Task.sleep(for: .milliseconds(150))
    #expect(calls.get() == afterStop, "被替换的循环不再刷新")

    // 公开入口的间隔下限为 180 秒：传 0 不得变成不间断刷新
    store.startAutoRefresh(intervalSeconds: 0)
    try? await Task.sleep(for: .milliseconds(150))
    #expect(calls.get() == afterStop)
    store.stopAutoRefresh()
}

/// 第一次睡眠停在 release 上且不响应取消，放行后正常返回：模拟定时器已到点、取消来不及让睡眠抛错。
/// 之后各次一律按已取消抛错，保证循环必定结束。
private func sleepReturningNormallyOnce(entered: Gate, release: Gate) -> @Sendable (Duration) async throws -> Void {
    let count = Box(0)
    return { _ in
        guard count.update({ c -> Int in c += 1; return c }) == 1 else { throw CancellationError() }
        entered.open()
        await release.wait()
    }
}

@Test(.timeLimit(.minutes(1))) @MainActor func loopCancelledAfterTimerFiredDoesNotRefresh() async {
    let suite = TestSuite(); defer { suite.remove() }
    let calls = Box(0)
    let fetcher: AgentFetcher = { _ in calls.update { $0 += 1 }; return FetchOutcome(reading: reading(1), issue: nil) }
    let store = UsageStore(defaults: suite.defaults, fetchers: [.codex: fetcher], enabledAgents: [.codex], now: { referenceNow })

    // 停止：取消发生在睡眠期间，睡眠随后正常返回
    var entered = Gate(), release = Gate()
    let stopped = store.startAutoRefresh(every: .seconds(1), sleep: sleepReturningNormallyOnce(entered: entered, release: release))
    await entered.wait()
    store.stopAutoRefresh()
    release.open()
    await stopped.value
    #expect(calls.get() == 0, "停止后的循环不再发起刷新")

    // 被新循环替换：同样的时序
    (entered, release) = (Gate(), Gate())
    let replaced = store.startAutoRefresh(every: .seconds(1), sleep: sleepReturningNormallyOnce(entered: entered, release: release))
    await entered.wait()
    store.startAutoRefresh(every: .seconds(3600))
    release.open()
    await replaced.value
    #expect(calls.get() == 0, "被替换的循环不再发起刷新")
    store.stopAutoRefresh()

    // 对照：未取消时，睡眠返回后照常刷新一次
    (entered, release) = (Gate(), Gate())
    let running = store.startAutoRefresh(every: .seconds(1), sleep: sleepReturningNormallyOnce(entered: entered, release: release))
    await entered.wait()
    release.open()
    await running.value
    #expect(calls.get() == 1)
    store.stopAutoRefresh()
}

@Test(.timeLimit(.minutes(1))) @MainActor func autoRefreshRespectsSuccessTTL() async {
    let suite = TestSuite(); defer { suite.remove() }
    let calls = Box(0)
    let fetcher: AgentFetcher = { _ in calls.update { $0 += 1 }; return FetchOutcome(reading: reading(1), issue: nil) }
    // 时钟不动：第一轮成功后，后续各轮都在 120 秒之内，应被跳过
    let store = UsageStore(defaults: suite.defaults, fetchers: [.codex: fetcher], enabledAgents: [.codex], now: { referenceNow })
    store.startAutoRefresh(every: .milliseconds(10))
    await waitUntil("第一轮完成") { calls.get() >= 1 }
    try? await Task.sleep(for: .milliseconds(150))
    store.stopAutoRefresh()
    #expect(calls.get() == 1, "定时刷新不强制")
}

@Test(.timeLimit(.minutes(1))) @MainActor func lateResultFromBeforeReopenDoesNotTouchNewRound() async {
    let suite = TestSuite(); defer { suite.remove() }
    let gates = [Gate(), Gate()]
    let calls = Box(0)
    let cancelled = Box<[Int]>([])
    let fetcher: AgentFetcher = { _ in
        let n = calls.update { c -> Int in c += 1; return c }
        await gates[n - 1].wait()
        if Task.isCancelled { cancelled.update { $0.append(n) } }
        return FetchOutcome(reading: reading(n), issue: nil)
    }
    let store = UsageStore(defaults: suite.defaults, fetchers: [.codex: fetcher], enabledAgents: [.codex], now: { referenceNow })

    let first = Task { await store.refresh(force: true) }
    await waitUntil("第一轮已开始") { calls.get() == 1 }
    store.setEnabledAgents([])
    #expect(store.refreshing.isEmpty, "关闭时立即移出刷新集合")
    store.setEnabledAgents([.codex])
    #expect(suite.defaults.object(forKey: AgentState.storageKey(.codex)) == nil, "重新开启本身不写存储键")

    let second = Task { await store.refresh(force: true, only: [.codex]) }
    await waitUntil("第二轮已开始") { calls.get() == 2 }
    // 第一轮的取数此时才返回：晚于新一轮的登记
    gates[0].open()
    await first.value
    #expect(cancelled.get() == [1], "只取消关闭前的那一轮")
    #expect(store.refreshing == [.codex], "迟到的旧任务不得移除新一轮的登记")
    #expect(store.states[.codex] == AgentState(), "迟到结果不进入状态")
    #expect(suite.defaults.object(forKey: AgentState.storageKey(.codex)) == nil, "迟到结果不写存储键")

    await store.refresh(force: true)
    #expect(calls.get() == 2, "新一轮进行中，不重复取数")
    gates[1].open()
    await second.value
    #expect(store.states[.codex]?.reading == reading(2))
    #expect(store.refreshing.isEmpty)
    #expect(suite.storedState(.codex) == store.states[.codex])
}

@Test @MainActor func initKeepsOnlyUnexpiredBackoffForDisabledAgents() {
    let suite = TestSuite(); defer { suite.remove() }
    var limited = backoffOnly(2, until: referenceNow + 300)
    limited.reading = reading(50)
    limited.lastSuccess = referenceNow - 500
    var expired = backoffOnly(1, until: referenceNow)      // 恰好到期，不再算退避
    expired.reading = reading(60)
    suite.store(limited, for: .codex)
    suite.store(expired, for: .deepseek)
    suite.defaults.set("not data", forKey: AgentState.storageKey(.antigravity))
    suite.defaults.set(Data("{broken".utf8), forKey: AgentState.storageKey(.claude))

    let store = UsageStore(defaults: suite.defaults, fetchers: [:], enabledAgents: [.claude], now: { referenceNow })
    #expect(store.states == [.claude: AgentState()], "只含已启用的家；损坏的状态按空状态处理")
    #expect(store.enabledAgents == [.claude])
    #expect(suite.storedState(.codex) == backoffOnly(2, until: referenceNow + 300), "未启用的家只留未到期的退避")
    #expect(suite.defaults.object(forKey: AgentState.storageKey(.deepseek)) == nil, "退避已到期的未启用家：键删除")
    #expect(suite.defaults.object(forKey: AgentState.storageKey(.antigravity)) == nil)
    #expect(suite.defaults.data(forKey: AgentState.storageKey(.claude)) == Data("{broken".utf8), "已启用家的键在首次应用结果前不改写")

    store.setEnabledAgents([.claude, .codex])
    #expect(store.states[.codex] == backoffOnly(2, until: referenceNow + 300))
}

@Test @MainActor func disablingDropsValuesAndKeepsBackoffOnlyWhileUnexpired() async {
    let suite = TestSuite(); defer { suite.remove() }
    let clock = Box(referenceNow)
    let contexts = Box<[FetchContext]>([])
    let fetcher: AgentFetcher = { context in
        let n = contexts.update { list -> Int in list.append(context); return list.count }
        return n == 1 ? FetchOutcome(reading: reading(10), issue: nil) : FetchOutcome(reading: nil, issue: .rateLimited(retryAfter: 600))
    }
    let store = UsageStore(defaults: suite.defaults, fetchers: [.codex: fetcher], enabledAgents: [.codex], now: { clock.get() })
    await store.refresh(force: true)
    await store.refresh(force: true)
    let until = referenceNow + 600
    #expect(store.states[.codex]?.backoff == BackoffState(consecutive429: 1, until: until), "Retry-After 比基础时长长时取 Retry-After")
    #expect(store.states[.codex]?.reading == reading(10), "限流时保留上次数值")
    #expect(store.states[.codex]?.lastSuccess == referenceNow)
    #expect(suite.storedState(.codex) == store.states[.codex], "每次应用后写入存储键")

    store.setEnabledAgents([])
    #expect(store.states.isEmpty)
    #expect(suite.storedState(.codex) == backoffOnly(1, until: until))
    await store.refresh(force: true)
    #expect(contexts.get().count == 2, "关闭后不取数")

    // 退避到期后再关闭：键删除
    store.setEnabledAgents([.codex])
    clock.update { $0 = until }
    store.setEnabledAgents([])
    #expect(suite.defaults.object(forKey: AgentState.storageKey(.codex)) == nil)

    // 重复设置同一集合不产生变化
    store.setEnabledAgents([])
    #expect(store.states.isEmpty && store.refreshing.isEmpty)
}

@Test @MainActor func backoffChangesOnlyOnRateLimitOrNetworkSuccess() async {
    let suite = TestSuite(); defer { suite.remove() }
    let clock = Box(referenceNow)
    let script: [FetchOutcome] = [
        FetchOutcome(reading: nil, issue: .rateLimited(retryAfter: 30)),
        FetchOutcome(reading: nil, issue: .network(code: -1009)),
        FetchOutcome(reading: reading(5), issue: .unauthorized),                      // 带读数但有问题：不算成功
        FetchOutcome(reading: nil, issue: nil),                                          // 健康但没有新读数（沿用上次）
        FetchOutcome(reading: reading(7, source: .claudeDesktopCache), issue: nil),
        FetchOutcome(reading: reading(9, source: .claudeOAuth), issue: nil),
    ]
    let contexts = Box<[FetchContext]>([])
    let fetcher: AgentFetcher = { context in
        script[contexts.update { list -> Int in list.append(context); return list.count } - 1]
    }
    let store = UsageStore(defaults: suite.defaults, fetchers: [.claude: fetcher], enabledAgents: [.claude], now: { clock.get() })
    let limited = BackoffState(consecutive429: 1, until: referenceNow + 180)

    await store.refresh(force: true)
    #expect(store.states[.claude]?.backoff == limited, "Retry-After 比基础时长短时取基础时长")
    #expect(contexts.get()[0].previous == nil && contexts.get()[0].now == referenceNow)

    for (step, expectedReading) in [(1, nil), (2, reading(5)), (3, reading(5)), (4, reading(7, source: .claudeDesktopCache))] as [(Int, AgentReading?)] {
        clock.update { $0 = referenceNow + Double(step) }
        await store.refresh(force: true)
        #expect(store.states[.claude]?.backoff == limited, "第 \(step + 1) 次结果不改退避")
        #expect(store.states[.claude]?.reading == expectedReading)
        #expect(contexts.get()[step].backoffUntil == referenceNow + 180)
        #expect(store.states[.claude]?.lastAttempt == referenceNow + Double(step))
    }
    #expect(contexts.get()[3].previous == reading(5), "上次读数随上下文传给 fetcher")
    #expect(store.states[.claude]?.lastSuccess == referenceNow + 4, "无问题即记为成功，含桌面版缓存")

    // 退避恰好到期：允许联网；联网成功后清零
    clock.update { $0 = referenceNow + 180 }
    await store.refresh(force: true)
    #expect(contexts.get()[5].networkAllowed)
    #expect(store.states[.claude]?.backoff == BackoffState())
    #expect(suite.storedState(.claude) == store.states[.claude])
}
