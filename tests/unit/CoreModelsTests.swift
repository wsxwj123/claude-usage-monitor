// 核心模型白盒单测（INTERFACE 3.1、3.2）：截断边界、容错解码、编码往返、退避时长、文案边界。
import Testing
import Foundation
@testable import UsageCore

private let referenceNow = Date(timeIntervalSince1970: 1_797_049_500)   // 2026-12-12T04:25:00Z

private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(text.utf8))
}

private func window(_ id: String, percent: Int = 10) -> QuotaWindow {
    QuotaWindow(id: id, label: id, shortLabel: id, usedPercent: percent, resetsAt: nil, notStarted: false)
}

@Test(arguments: [
    (String(repeating: "a", count: 24), String(repeating: "a", count: 24)),
    (String(repeating: "a", count: 25), String(repeating: "a", count: 23) + "…"),
    ("", ""),
    // 按 Character 计数：家庭 emoji 与组合音标各算一个，不被拆开
    (String(repeating: "👨‍👩‍👧‍👦", count: 25), String(repeating: "👨‍👩‍👧‍👦", count: 23) + "…"),
    (String(repeating: "e\u{301}", count: 24), String(repeating: "e\u{301}", count: 24)),
])
func quotaWindowLabelTruncatesAt24Characters(_ input: String, _ expected: String) {
    #expect(window("w").label == "w")
    let made = QuotaWindow(id: "w", label: input, shortLabel: "s", usedPercent: 0, resetsAt: nil, notStarted: false)
    #expect(made.label == expected)
}

@Test(arguments: [
    ("12345678", "12345678"), ("123456789", "1234567…"), ("超长模型名称🚀甲乙", "超长模型名称🚀…"), ("周", "周"),
])
func quotaWindowShortLabelTruncatesAt8Characters(_ input: String, _ expected: String) {
    let made = QuotaWindow(id: "w", label: "l", shortLabel: input, usedPercent: 0, resetsAt: nil, notStarted: false)
    #expect(made.shortLabel == expected)
}

@Test func quotaWindowKeepsRawPercentAndDropsResetWhenNotStarted() {
    let reset = referenceNow + 3600
    let over = QuotaWindow(id: "a", label: "a", shortLabel: "a", usedPercent: 150, resetsAt: reset, notStarted: false)
    #expect(over.usedPercent == 150)
    #expect(over.resetsAt == reset)
    let negative = QuotaWindow(id: "a", label: "a", shortLabel: "a", usedPercent: -5, resetsAt: nil, notStarted: false)
    #expect(negative.usedPercent == -5)
    // notStarted 为 true 时 resetsAt 必须为 nil
    let idle = QuotaWindow(id: "a", label: "a", shortLabel: "a", usedPercent: 0, resetsAt: reset, notStarted: true)
    #expect(idle.resetsAt == nil)
    #expect(idle.notStarted)
}

@Test func quotaWindowDecodingFillsDefaultsAndRequiresID() throws {
    // 只有 id：label 取 id，shortLabel 取 label，其余取默认
    #expect(try decode(QuotaWindow.self, #"{"id":"session"}"#) == window("session", percent: 0))
    // label 存在、shortLabel 缺失：shortLabel 取已确定的 label，并各自按上限截断
    let long = try decode(QuotaWindow.self, #"{"id":"x","label":"abcdefghijklmnopqrstuvwxyz"}"#)
    #expect(long.label == "abcdefghijklmnopqrstuvw…")
    #expect(long.shortLabel == "abcdefg…")
    // 类型不符按缺失处理
    let wrong = try decode(QuotaWindow.self,
                           #"{"id":"x","label":7,"shortLabel":[],"usedPercent":"多","resetsAt":"明天","notStarted":"yes"}"#)
    #expect(wrong == window("x", percent: 0))
    // 多余键忽略
    #expect(try decode(QuotaWindow.self, #"{"id":"x","rawOutput":"SENTINEL","usedPercent":42}"#) == window("x", percent: 42))
    // id 缺失或类型不符：解码失败
    #expect(throws: (any Error).self) { try decode(QuotaWindow.self, #"{"label":"x"}"#) }
    #expect(throws: (any Error).self) { try decode(QuotaWindow.self, #"{"id":5}"#) }
    #expect(throws: (any Error).self) { try decode(QuotaWindow.self, "[]") }
}

@Test func agentReadingDecodingDropsOnlyInvalidWindows() throws {
    let mixed = try decode(AgentReading.self, """
        {"windows":[{"id":"a"},{"label":"x"},7,null,"text",[1],{"id":"b","usedPercent":3}],
         "balance":"无","platform":5,"source":"codexAPI","dataTime":786000000}
        """)
    #expect(mixed.windows == [window("a", percent: 0), window("b", percent: 3)])
    #expect(mixed.balance == nil)
    #expect(mixed.platform == nil)
    #expect(mixed.source == .codexAPI)
    #expect(mixed.dataTime == Date(timeIntervalSinceReferenceDate: 786_000_000))

    // windows 缺失或不是数组取 []
    #expect(try decode(AgentReading.self, #"{"source":"claudeOAuth","dataTime":1}"#).windows.isEmpty)
    #expect(try decode(AgentReading.self, #"{"windows":{"id":"a"},"source":"claudeOAuth","dataTime":1}"#).windows.isEmpty)

    // 必需字段缺失或非法：整个读数解码失败
    #expect(throws: (any Error).self) { try decode(AgentReading.self, #"{"windows":[],"dataTime":1}"#) }
    #expect(throws: (any Error).self) { try decode(AgentReading.self, #"{"windows":[],"source":"futureSource","dataTime":1}"#) }
    #expect(throws: (any Error).self) { try decode(AgentReading.self, #"{"windows":[],"source":"codexAPI","dataTime":"昨天"}"#) }
}

@Test func balanceAndPlatformDecodingAreLenient() throws {
    let empty = try decode(AccountBalance.self, "{}")
    #expect(empty == AccountBalance(currency: "", total: 0, toppedUp: nil, granted: nil, isAvailable: false))
    #expect(empty.isInsufficient)
    let partial = try decode(AccountBalance.self, #"{"currency":"CNY","total":12.5,"toppedUp":"x","isAvailable":true}"#)
    #expect(partial == AccountBalance(currency: "CNY", total: 12.5, toppedUp: nil, granted: nil, isAvailable: true))

    #expect(try decode(DeepSeekPlatformStats.self, "{}")
            == DeepSeekPlatformStats(currency: nil, totalCost: nil, last30Days: nil, issue: nil))
    let stats = try decode(DeepSeekPlatformStats.self, """
        {"currency":"CNY","totalCost":3.5,"last30Days":{"cacheHitTokens":1},"issue":{"futureCase":{}}}
        """)
    // last30Days 缺成员、issue 为未知类型：各自取 nil，其余保留
    #expect(stats == DeepSeekPlatformStats(currency: "CNY", totalCost: 3.5, last30Days: nil, issue: nil))
}

@Test(arguments: [
    (AccountBalance(currency: "CNY", total: 10, toppedUp: 8, granted: 2, isAvailable: true), false),
    (AccountBalance(currency: "CNY", total: 10, toppedUp: nil, granted: nil, isAvailable: false), true),
    (AccountBalance(currency: "USD", total: 0, toppedUp: nil, granted: nil, isAvailable: true), true),
    (AccountBalance(currency: "USD", total: -0.01, toppedUp: nil, granted: nil, isAvailable: true), true),
    (AccountBalance(currency: "USD", total: 0.01, toppedUp: nil, granted: nil, isAvailable: true), false),
])
func balanceIsInsufficientWhenUnavailableOrNotPositive(_ balance: AccountBalance, _ expected: Bool) {
    #expect(balance.isInsufficient == expected)
}

@Test func agentStateDecodingKeepsValidFieldsAndBackoff() throws {
    #expect(try decode(AgentState.self, "{}") == AgentState())
    #expect(AgentState().backoff == BackoffState(consecutive429: 0, until: nil))

    let partial = try decode(AgentState.self, """
        {"reading":{"windows":[]},"issue":{"futureCase":{}},"lastSuccess":786000000,"lastAttempt":"x",
         "backoff":{"until":786000300}}
        """)
    #expect(partial.reading == nil)
    #expect(partial.issue == nil)
    #expect(partial.lastSuccess == Date(timeIntervalSinceReferenceDate: 786_000_000))
    #expect(partial.lastAttempt == nil)
    // 计数缺失时仍保留截止时间：尚未到期的退避不能因解码而丢失
    #expect(partial.backoff == BackoffState(consecutive429: 0, until: Date(timeIntervalSinceReferenceDate: 786_000_300)))

    #expect(throws: (any Error).self) { try decode(AgentState.self, "[]") }
}

@Test func agentStateRoundTripsThroughDefaultJSONCoding() throws {
    var state = AgentState()
    state.reading = AgentReading(
        windows: [QuotaWindow(id: "session", label: "5h", shortLabel: "5h", usedPercent: 20,
                              resetsAt: referenceNow + 14_100, notStarted: false),
                  QuotaWindow(id: "idle", label: "周", shortLabel: "周", usedPercent: 0, resetsAt: nil, notStarted: true)],
        balance: AccountBalance(currency: "CNY", total: 23.45, toppedUp: 20, granted: 3.45, isAvailable: true),
        platform: DeepSeekPlatformStats(
            currency: "CNY", totalCost: 1.5,
            last30Days: TokenUsage(cacheHitTokens: 1, cacheMissTokens: 2, outputTokens: 3, requests: 4),
            issue: .serviceError(code: 50001)),
        source: .deepseekAPI, dataTime: referenceNow)
    state.lastSuccess = referenceNow
    state.lastAttempt = referenceNow + 1
    state.backoff = BackoffState(consecutive429: 3, until: referenceNow + 720)

    let allIssues: [AgentIssue] = [
        .notLoggedIn, .credentialUnreadable, .credentialExpired, .unauthorized, .rateLimited(retryAfter: 574),
        .rateLimited(retryAfter: nil), .backoff(until: referenceNow + 90), .notRunning, .network(code: -1009),
        .httpStatus(502), .serviceError(code: 40001), .unparseable,
    ]
    for issue in allIssues {
        state.issue = issue
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(AgentState.self, from: data) == state, "\(issue)")
    }
}

@Test func storageKeysAndSourcesFollowContract() {
    #expect(AgentID.allCases.map(AgentState.storageKey) == [
        "AgentState.v2.claude", "AgentState.v2.codex", "AgentState.v2.deepseek", "AgentState.v2.antigravity",
    ])
    let sources: [DataSource] = [.claudeDesktopCache, .claudeOAuth, .codexAPI, .deepseekAPI, .antigravityLocal]
    #expect(sources.map(\.usesNetwork) == [false, true, true, true, true])
    #expect(AgentID.allCases.map(\.info.menubarTag) == ["CL", "CX", "DS", "AG"])
    #expect(AgentID.allCases.map(\.info.prefixesMenubarLabel) == [false, true, true, true])
    #expect(AgentID.antigravity.info.loginHint == nil)
    #expect(AgentID.codex.info.loginHint == "请在 Codex 中用 ChatGPT 账号登录")
}

@Test func fetchContextAllowsNetworkOnlyOutsideBackoff() {
    #expect(FetchContext(now: referenceNow, previous: nil, backoffUntil: nil).networkAllowed)
    // 截止时间已过也算退避中：是否到期由调度器判断后传 nil
    #expect(!FetchContext(now: referenceNow, previous: nil, backoffUntil: referenceNow - 1).networkAllowed)
    let outcome = FetchOutcome(reading: nil, issue: .notRunning)
    #expect(outcome.reading == nil)
    #expect(outcome.issue == .notRunning)
}

@Test(arguments: [
    (Int.min, nil, 0.0), (0, 9999, 0.0), (1, nil, 180.0), (3, 721, 721.0), (3, 720, 720.0), (4, 901, 901.0),
    (5, 3600, 3600.0), (5, 3601, 3600.0), (2, Int.min, 360.0), (63, nil, 900.0), (65, nil, 900.0),
] as [(Int, Int?, Double)])
func backoffDelayTakesLargerOfBaseAndClampedRetryAfter(_ n: Int, _ retryAfter: Int?, _ expected: Double) {
    #expect(BackoffState.delay(afterConsecutive: n, retryAfter: retryAfter) == expected)
}

@Test(arguments: [
    (0.0, 1), (0.001, 1), (1.0, 1), (1.001, 2), (59.5, 60), (3600.0, 3600), (-100.0, 1),
    // 极端日期不得在转整数时崩溃
    (Double.greatestFiniteMagnitude, 1_000_000_000),
])
func backoffMessageRoundsRemainingSecondsUp(_ offset: Double, _ expected: Int) {
    let issue = AgentIssue.backoff(until: referenceNow.addingTimeInterval(offset))
    #expect(issue.message(agent: .codex, now: referenceNow) == "接口限流中，显示上次数据（\(expected)s 后自动重试）")
}

@Test func issueMessagesNeverCarryClaudeAdviceForOtherAgents() {
    let advice = "打开 Claude Desktop 可避免限流"
    for agent in AgentID.allCases {
        for issue in [AgentIssue.rateLimited(retryAfter: 1), .backoff(until: referenceNow + 5)] {
            #expect(issue.message(agent: agent, now: referenceNow).hasSuffix(advice) == (agent == .claude))
        }
        // 非限流问题对任何一家都不带这句
        #expect(!AgentIssue.unauthorized.message(agent: agent, now: referenceNow).contains(advice))
    }
    #expect(AgentIssue.notLoggedIn.message(agent: .codex, now: referenceNow) == "未检测到 Codex 登录，请在 Codex 中用 ChatGPT 账号登录")
    #expect(AgentIssue.network(code: -1203).message(agent: .claude, now: referenceNow) == "网络错误（安全连接失败），显示上次数据")
    #expect(AgentIssue.network(code: -1199).message(agent: .claude, now: referenceNow) == "网络错误（代码 -1199），显示上次数据")
    #expect(AgentIssue.network(code: -999).message(agent: .claude, now: referenceNow) == "网络错误（代码 -999），显示上次数据")
}
