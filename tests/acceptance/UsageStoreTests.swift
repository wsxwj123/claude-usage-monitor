// 刷新调度：故障隔离、并发去重、刷新名单、关闭取消、退避状态机与持久化（INTERFACE 3.11）。
import Testing
import Foundation
@testable import UsageCore

func outcome(_ r: AgentReading?, _ issue: AgentIssue? = nil) -> FetchOutcome { FetchOutcome(reading: r, issue: issue) }
func codexReading(_ pct: Int, _ time: Date) -> AgentReading { reading([W("rate_limit.18000", "5h", "5h", pct)], .codexAPI, time) }

@MainActor func makeStore(_ suite: Suite, _ probes: [AgentID: ProbeFetcher], enabled: Set<AgentID>, clock: TestClock) -> UsageStore {
    UsageStore(defaults: suite.defaults, fetchers: probes.mapValues { $0.fetcher }, enabledAgents: enabled, now: clock.now)
}

@Test(.timeLimit(.minutes(1))) @MainActor
func 刷新调度_一家失败保留上次数值且慢的一家不拖住其他家() async {
    let suite = Suite(); defer { suite.remove() }
    let clock = TestClock()
    let claudeFirst = reading(claudeNew, .claudeOAuth, T0)
    let claude = ProbeFetcher { n in n == 1 ? outcome(claudeFirst) : outcome(nil, .network(code: -1009)) }
    let codex = ProbeFetcher { n in outcome(codexReading(n == 1 ? 37 : 40, T0 + Double(n - 1) * 200)) }
    let deepseek = ProbeFetcher { _ in outcome(ds("CNY", 23.45)) }
    let store = makeStore(suite, [.claude: claude, .codex: codex, .deepseek: deepseek], enabled: [.claude, .codex, .deepseek], clock: clock)
    await store.refresh(force: true)

    clock.set(T0 + 200)
    deepseek.close()
    let pending = Task { await store.refresh(force: true) }
    await waitUntil("Codex 新数据已应用") { store.states[.codex]?.reading == codexReading(40, T0 + 200) }
    await waitUntil("Claude 失败已应用") { store.states[.claude]?.lastAttempt == T0 + 200 }
    #expect(store.refreshing == [.deepseek], "慢的一家仍在刷新，其他家已完成")
    #expect(store.states[.claude]?.reading == claudeFirst, "失败的一家保留上次数值")
    #expect(store.states[.claude]?.issue == .network(code: -1009))
    #expect(store.states[.claude]?.lastSuccess == T0)
    #expect(store.states[.codex]?.issue == nil)
    deepseek.open()
    await pending.value
    #expect(store.refreshing.isEmpty)
    #expect(store.states[.deepseek]?.lastSuccess == T0 + 200)
}

@Test(.timeLimit(.minutes(1))) @MainActor
func 刷新调度_取数进行中再次刷新不重复取数() async {
    let suite = Suite(); defer { suite.remove() }
    let clock = TestClock()
    let codex = ProbeFetcher { _ in outcome(codexReading(37, T0)) }
    let store = makeStore(suite, [.codex: codex], enabled: [.codex], clock: clock)
    codex.close()
    let first = Task { await store.refresh(force: true) }
    await waitUntil("Codex 取数已开始") { codex.callCount == 1 }
    await store.refresh(force: true)
    await store.refresh(force: false)
    #expect(codex.callCount == 1)
    #expect(store.refreshing == [.codex])
    codex.open()
    await first.value
    #expect(codex.callCount == 1)
    #expect(store.refreshing.isEmpty)
    await store.refresh(force: true)
    #expect(codex.callCount == 2, "上一轮结束后应能再次刷新")
}

struct ListCase: Sendable, CustomTestStringConvertible {
    let name: String
    let enabled: Set<AgentID>
    var withFetcher: Set<AgentID> = Set(AgentID.allCases)
    var primed = false
    var elapsed: Double = 0
    let force: Bool
    var only: Set<AgentID>? = nil
    let called: Set<AgentID>
    var testDescription: String { name }
}
let listCases: [ListCase] = [
    .init(name: "从未成功过_非强制也刷新", enabled: [.claude, .codex], force: false, called: [.claude, .codex]),
    .init(name: "100 秒前刚成功_非强制跳过", enabled: [.codex], primed: true, elapsed: 100, force: false, called: []),
    .init(name: "恰好 120 秒_非强制刷新", enabled: [.codex], primed: true, elapsed: 120, force: false, called: [.codex]),
    .init(name: "100 秒前刚成功_强制刷新", enabled: [.codex], primed: true, elapsed: 100, force: true, called: [.codex]),
    .init(name: "only 只含 Codex", enabled: [.claude, .codex], force: true, only: [.codex], called: [.codex]),
    .init(name: "only 指向未启用的家_不取数", enabled: [.claude], force: true, only: [.codex], called: []),
    .init(name: "未启用的家不取数", enabled: [.claude], force: true, called: [.claude]),
    .init(name: "启用但没有 fetcher_跳过不崩溃", enabled: [.claude, .codex], withFetcher: [.claude], force: true, called: [.claude]),
]

@Test(arguments: listCases) @MainActor
func 刷新调度_本轮名单按启用状态TTL与only筛选(_ c: ListCase) async {
    let suite = Suite(); defer { suite.remove() }
    let clock = TestClock()
    var probes: [AgentID: ProbeFetcher] = [:]
    for agent in c.withFetcher { probes[agent] = ProbeFetcher { _ in outcome(codexReading(1, T0)) } }
    let store = makeStore(suite, probes, enabled: c.enabled, clock: clock)
    if c.primed { await store.refresh(force: true) }
    let before = probes.mapValues { $0.callCount }
    clock.set(T0 + c.elapsed)
    await store.refresh(force: c.force, only: c.only)
    let called = Set(probes.filter { $0.value.callCount > before[$0.key]! }.keys)
    #expect(called == c.called)
}

@Test(.timeLimit(.minutes(1))) @MainActor
func 刷新调度_关闭某家即取消请求清除缓存且关后立即重开也丢弃迟到结果() async {
    let suite = Suite(); defer { suite.remove() }
    let clock = TestClock()
    let claudeReading = reading(claudeNew, .claudeOAuth, T0)
    let claude = ProbeFetcher { _ in outcome(claudeReading) }
    let codex = ProbeFetcher { n in outcome(codexReading(n == 1 ? 37 : 99, T0)) }
    let store = makeStore(suite, [.claude: claude, .codex: codex], enabled: [.claude, .codex], clock: clock)
    await store.refresh(force: true)
    #expect(store.states[.codex]?.reading == codexReading(37, T0))

    clock.set(T0 + 10)
    codex.close()
    let pending = Task { await store.refresh(force: true, only: [.codex]) }
    await waitUntil("Codex 取数已开始") { codex.callCount == 2 }
    store.setEnabledAgents([.claude])
    #expect(store.enabledAgents == [.claude])
    #expect(store.states[.codex] == nil)
    #expect(suite.defaults.object(forKey: AgentState.storageKey(.codex)) == nil, "无退避时应删除该家的缓存键")
    #expect(store.states[.claude]?.reading == claudeReading, "其他家不受影响")
    store.setEnabledAgents([.claude, .codex])
    #expect(store.states[.codex] == AgentState(), "重开后不应出现旧数值")
    await pending.value
    #expect(codex.sawCancel.get(), "进行中的取数应收到取消")
    #expect(store.states[.codex]?.reading == nil, "迟到结果应被丢弃")
    #expect(codex.callCount == 2)
}

@Test(.timeLimit(.minutes(1))) @MainActor
func 刷新调度_连续限流退避累进且只有联网成功才清零() async {
    let suite = Suite(); defer { suite.remove() }
    let clock = TestClock()
    let until2 = T0 + 200 + 360
    let desktop = reading(claudeNew, .claudeDesktopCache, T0 + 100)
    let oauth = reading(claudeNew, .claudeOAuth, T0 + 600)
    let claude = ProbeFetcher { n in
        switch n {
        case 1, 2: return outcome(nil, .rateLimited(retryAfter: nil))
        case 3: return outcome(nil, .backoff(until: until2))
        case 4: return outcome(desktop)
        default: return outcome(oauth)
        }
    }
    let store = makeStore(suite, [.claude: claude], enabled: [.claude], clock: clock)
    await store.refresh(force: true)
    #expect(store.states[.claude]?.backoff == BackoffState(consecutive429: 1, until: T0 + 180))
    #expect(store.states[.claude]?.issue == .rateLimited(retryAfter: nil))

    clock.set(T0 + 200)
    await store.refresh(force: true)
    #expect(claude.contexts.get()[1].networkAllowed == true, "退避到期后允许联网")
    #expect(store.states[.claude]?.backoff == BackoffState(consecutive429: 2, until: until2))

    clock.set(T0 + 210)
    await store.refresh(force: true)
    #expect(claude.contexts.get()[2].networkAllowed == false, "手动刷新也受退避约束")
    #expect(claude.contexts.get()[2].backoffUntil == until2)
    #expect(store.states[.claude]?.backoff == BackoffState(consecutive429: 2, until: until2))

    clock.set(T0 + 220)
    await store.refresh(force: true)
    #expect(store.states[.claude]?.reading == desktop)
    #expect(store.states[.claude]?.issue == nil)
    #expect(store.states[.claude]?.lastSuccess == T0 + 220)
    #expect(store.states[.claude]?.backoff == BackoffState(consecutive429: 2, until: until2), "桌面缓存成功不清零退避")

    clock.set(T0 + 600)
    await store.refresh(force: true)
    #expect(claude.contexts.get()[4].networkAllowed == true)
    #expect(store.states[.claude]?.backoff == BackoffState(consecutive429: 0, until: nil), "联网成功后清零")
}

@Test(arguments: ["关闭后重新开启", "重启 app"]) @MainActor
func 刷新调度_关后再开或重启都不绕过限流退避(_ mode: String) async {
    let suite = Suite(); defer { suite.remove() }
    let clock = TestClock()
    let first = reading(claudeNew, .claudeOAuth, T0)
    let claude = ProbeFetcher { n in n == 1 ? outcome(first) : outcome(nil, .rateLimited(retryAfter: nil)) }
    let store = makeStore(suite, [.claude: claude], enabled: [.claude], clock: clock)
    await store.refresh(force: true)
    clock.set(T0 + 200); await store.refresh(force: true)
    clock.set(T0 + 400); await store.refresh(force: true)
    let snapshot = store.states[.claude]!
    #expect(snapshot.backoff == BackoffState(consecutive429: 2, until: T0 + 400 + 360))
    clock.set(T0 + 410)

    let target: UsageStore
    if mode == "关闭后重新开启" {
        store.setEnabledAgents([])
        #expect(suite.defaults.object(forKey: AgentState.storageKey(.claude)) != nil, "退避未到期时键应保留")
        store.setEnabledAgents([.claude])
        var onlyBackoff = AgentState()
        onlyBackoff.backoff = snapshot.backoff
        #expect(store.states[.claude] == onlyBackoff, "缓存数值清除，只保留退避")
        target = store
    } else {
        target = makeStore(suite, [.claude: claude], enabled: [.claude], clock: clock)
        #expect(target.states == store.states, "重建后状态与之前一致")
    }
    await target.refresh(force: true, only: [.claude])
    #expect(claude.callCount == 4)
    #expect(claude.contexts.get().last?.networkAllowed == false)
    #expect(claude.contexts.get().last?.backoffUntil == T0 + 760)
}
