// 菜单栏模型白盒单测（INTERFACE 3.12）：有效 agent 的回退顺序、前缀只加在首格、余额型与无数据的边界。
import Testing
import Foundation
@testable import UsageCore

private let referenceNow = Date(timeIntervalSince1970: 1_797_049_500)   // 2026-12-12T04:25:00Z

private func window(_ id: String, _ short: String, _ percent: Int) -> QuotaWindow {
    QuotaWindow(id: id, label: "标签 \(id)", shortLabel: short, usedPercent: percent, resetsAt: nil, notStarted: false)
}
private func state(windows: [QuotaWindow] = [], balance: AccountBalance? = nil, source: DataSource = .codexAPI, issue: AgentIssue? = nil) -> AgentState {
    var state = AgentState()
    state.reading = AgentReading(windows: windows, balance: balance, platform: nil, source: source, dataTime: referenceNow)
    state.issue = issue
    return state
}
private func settings(agent: AgentID, enabled: Set<AgentID>, windows: [String: String] = [:]) -> AppSettings {
    var settings = AppSettings()
    settings.agentOrder = [agent]
    settings.enabledAgents = enabled
    settings.menubarWindows = windows
    return settings
}
private func cells(_ model: MenubarModel) -> [String] {
    model.cells.map { "\($0.label)|\($0.value)|\($0.percent.map(String.init) ?? "nil")|\($0.isAlert)" }
}

@Test func effectiveAgentFallsBackInDisplayOrder() {
    #expect(Menubar.effectiveAgent(settings: settings(agent: .deepseek, enabled: [.deepseek, .claude])) == .deepseek)
    #expect(Menubar.effectiveAgent(settings: settings(agent: .claude, enabled: [.antigravity, .deepseek])) == .deepseek)
    #expect(Menubar.effectiveAgent(settings: settings(agent: .codex, enabled: [])) == nil)
}

@Test func effectiveAgentFollowsCustomOrderNotDeclarationOrder() {
    // 顺序中靠前的两家关闭：取顺序中第一个开启的 codex；按 allCases 的先后会得到 claude
    var custom = AppSettings()
    custom.agentOrder = [.antigravity, .deepseek, .codex, .claude]
    custom.enabledAgents = [.claude, .codex]
    custom.menubarWindows = ["codex": "all"]
    #expect(Menubar.effectiveAgent(settings: custom) == .codex)
    // 格子取自同一家，窗口选择也按这一家
    let model = Menubar.model(settings: custom, states: [.codex: state(windows: [window("a", "5h", 37), window("b", "周", 12)]),
                                                         .claude: state(windows: [window("session", "5h", 20)], source: .claudeOAuth)])
    #expect(cells(model) == ["CX 5h|37%|37|false", "周|12%|12|false"])
}

@Test func prefixIsAddedToFirstCellOnly() {
    let antigravity = state(windows: [window("a", "G5h", 6), window("b", "G周", 98), window("c", "C5h", 0)], source: .antigravityLocal)
    let all = Menubar.model(settings: settings(agent: .antigravity, enabled: [.antigravity], windows: ["antigravity": "all"]), states: [.antigravity: antigravity])
    #expect(cells(all) == ["AG G5h|6%|6|false", "G周|98%|98|false", "C5h|0%|0|false"])
    #expect(!all.dimmed)

    // 选中的不是第一个窗口时，它成为首格，同样带前缀
    let second = Menubar.model(settings: settings(agent: .antigravity, enabled: [.antigravity], windows: ["antigravity": "b"]), states: [.antigravity: antigravity])
    #expect(cells(second) == ["AG G周|98%|98|false"])
}

@Test func placeholdersWhenThereIsNothingToShow() {
    let codex = settings(agent: .codex, enabled: [.codex], windows: ["codex": "all"])
    #expect(cells(Menubar.model(settings: codex, states: [:])) == ["CX|--%|nil|false"], "状态表里没有该家")
    #expect(cells(Menubar.model(settings: codex, states: [.codex: state(windows: [])])) == ["CX|--%|nil|false"], "有读数但没有窗口")
    #expect(cells(Menubar.model(settings: codex, states: [.codex: state(windows: [window("w", "5h", -3)])])) == ["CX 5h|-3%|-3|false"], "百分比原样显示")

    let deepseek = settings(agent: .deepseek, enabled: [.deepseek])
    #expect(cells(Menubar.model(settings: deepseek, states: [:])) == ["DS|--|nil|false"])
    let failing = Menubar.model(settings: deepseek, states: [.deepseek: { var s = AgentState(); s.issue = .notLoggedIn; return s }()])
    #expect(cells(failing) == ["DS|--|nil|false"])
    #expect(failing.dimmed, "没有读数时有问题也变暗")
}

@Test func balanceCellFollowsReadingRatherThanAgent() {
    let euro = AccountBalance(currency: "EUR", total: 12.3, toppedUp: nil, granted: nil, isAvailable: true)
    // 余额格子由读数是否带余额决定：即使所选的家不是 DeepSeek，也按余额显示并忽略窗口选择
    let model = Menubar.model(settings: settings(agent: .codex, enabled: [.codex], windows: ["codex": "all"]),
                              states: [.codex: state(windows: [window("w", "5h", 50)], balance: euro, issue: .unauthorized)])
    #expect(cells(model) == ["CX|12.30 EUR|nil|false"])
    #expect(model.dimmed)

    let empty = AccountBalance(currency: "CNY", total: 0, toppedUp: nil, granted: nil, isAvailable: true)
    let insufficient = Menubar.model(settings: settings(agent: .deepseek, enabled: [.deepseek]), states: [.deepseek: state(balance: empty, source: .deepseekAPI)])
    #expect(cells(insufficient) == ["DS|¥0.00|nil|true"], "余额为 0 也标红")
}

@Test func windowOptionsKeepUnknownCurrentSelectionOnce() {
    let reading = state(windows: [window("a", "A", 1), window("b", "B", 2)]).reading
    func ids(_ agent: AgentID, _ current: String) -> [String] { Menubar.windowOptions(for: agent, reading: reading, current: current).map(\.id) }
    #expect(ids(.codex, "b") == ["all", "a", "b"])
    #expect(ids(.codex, "all") == ["all", "a", "b"])
    #expect(ids(.codex, "gone") == ["all", "a", "b", "gone"])
    #expect(ids(.deepseek, "balance") == ["balance"], "余额型不列窗口")
    #expect(Menubar.windowOptions(for: .codex, reading: reading, current: "a")[1].title == "标签 a")
}
