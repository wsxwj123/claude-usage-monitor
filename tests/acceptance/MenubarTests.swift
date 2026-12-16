// 菜单栏格子模型与窗口选项（INTERFACE 3.12）。
import Testing
import Foundation
@testable import UsageCore

struct Cell: Sendable { let label: String, value: String, percent: Int?, alert: Bool
    init(_ label: String, _ value: String, _ percent: Int?, _ alert: Bool = false) { self.label = label; self.value = value; self.percent = percent; self.alert = alert }
}
func ds(_ currency: String, _ total: Double, available: Bool = true) -> AgentReading {
    AgentReading(windows: [], balance: AccountBalance(currency: currency, total: total, toppedUp: nil, granted: nil, isAvailable: available),
                 platform: nil, source: .deepseekAPI, dataTime: T0)
}
struct MenubarCase: Sendable, CustomTestStringConvertible {
    let name: String
    var order: [AgentID] = AgentID.allCases   // 2026-12-16 改写：原为单选的 agent；菜单栏那家改由顺序与开启集合决定（3.12）
    let enabled: Set<AgentID>
    var windows: [String: String] = [:]
    let states: @Sendable () -> [AgentID: AgentState]
    let cells: [Cell]
    var dimmed = false
    var testDescription: String { name }
}
func st(_ r: AgentReading?, _ issue: AgentIssue? = nil) -> AgentState { var s = AgentState(); s.reading = r; s.issue = issue; return s }
let menubarCases: [MenubarCase] = [
    .init(name: "Claude 5h", enabled: [.claude], windows: ["claude": "session"], states: { [.claude: st(reading(claudeNew, .claudeOAuth, T0))] },
          cells: [Cell("5h", "20%", 20)]),
    .init(name: "Claude 未设置窗口_默认 5h", enabled: [.claude], states: { [.claude: st(reading(claudeNew, .claudeOAuth, T0))] },
          cells: [Cell("5h", "20%", 20)]),
    .init(name: "Claude 全部_不加前缀", enabled: [.claude], windows: ["claude": "all"], states: { [.claude: st(reading(claudeNew, .claudeOAuth, T0))] },
          cells: [Cell("5h", "20%", 20), Cell("周", "14%", 14), Cell("Fable", "6%", 6)]),
    .init(name: "Codex 全部_首格带前缀", enabled: [.codex], windows: ["codex": "all"], states: { [.codex: st(reading(codexOK, .codexAPI, T0))] },
          cells: [Cell("CX 5h", "37%", 37), Cell("周", "12%", 12)]),
    .init(name: "Codex 选周", enabled: [.codex], windows: ["codex": "rate_limit.604800"], states: { [.codex: st(reading(codexOK, .codexAPI, T0))] },
          cells: [Cell("CX 周", "12%", 12)]),
    .init(name: "Codex 所选窗口已不存在_取第一个", enabled: [.codex], windows: ["codex": "gone"], states: { [.codex: st(reading(codexOK, .codexAPI, T0))] },
          cells: [Cell("CX 5h", "37%", 37)]),
    .init(name: "Codex 无读数", enabled: [.codex], states: { [.codex: AgentState()] }, cells: [Cell("CX", "--%", nil)]),
    .init(name: "Antigravity 默认窗口", enabled: [.antigravity], states: { [.antigravity: st(reading(agOK, .antigravityLocal, T0))] },
          cells: [Cell("AG G5h", "6%", 6)]),
    .init(name: "DeepSeek 人民币余额", enabled: [.deepseek], states: { [.deepseek: st(ds("CNY", 23.4549415))] }, cells: [Cell("DS", "¥23.45", nil)]),
    .init(name: "DeepSeek 余额不足标红", enabled: [.deepseek], states: { [.deepseek: st(ds("CNY", 0, available: false))] },
          cells: [Cell("DS", "¥0.00", nil, true)]),
    .init(name: "DeepSeek 美元余额", enabled: [.deepseek], states: { [.deepseek: st(ds("USD", 5.5))] }, cells: [Cell("DS", "$5.50", nil)]),
    .init(name: "DeepSeek 无读数", enabled: [.deepseek], states: { [.deepseek: AgentState()] }, cells: [Cell("DS", "--", nil)]),
    .init(name: "所选的家有问题_变暗且保留上次数值", enabled: [.claude],
          states: { [.claude: st(reading(claudeNew, .claudeOAuth, T0), .rateLimited(retryAfter: nil))] }, cells: [Cell("5h", "20%", 20)], dimmed: true),
    // 2026-12-14 修订：余额是本次从平台取得的，也照样变暗
    .init(name: "DeepSeek API key 未通过_显示本次平台余额且变暗", enabled: [.deepseek],
          states: { [.deepseek: st(ds("CNY", 23.45494151), .apiKeyRejected)] }, cells: [Cell("DS", "¥23.45", nil)], dimmed: true),
    .init(name: "其他家有问题_不变暗", enabled: [.claude, .codex],
          states: { [.claude: st(reading(claudeNew, .claudeOAuth, T0)), .codex: st(nil, .unauthorized)] }, cells: [Cell("5h", "20%", 20)]),
    // 2026-12-16 改写：原名"所选的家被关闭_显示第一个已启用的"；默认顺序下排第一的 Claude 关闭，显示顺序中下一个开启的家
    .init(name: "排第一的家被关闭_显示顺序中下一个开启的家", enabled: [.codex, .antigravity],
          states: { [.codex: st(reading(codexOK, .codexAPI, T0)), .antigravity: st(reading(agOK, .antigravityLocal, T0))] }, cells: [Cell("CX 5h", "37%", 37)]),
    // 2026-12-16 新增：取家按顺序而非默认先后（默认先后会取 Codex）
    .init(name: "自定义顺序_显示顺序中第一个开启的Antigravity", order: [.claude, .antigravity, .codex, .deepseek], enabled: [.codex, .antigravity],
          states: { [.codex: st(reading(codexOK, .codexAPI, T0)), .antigravity: st(reading(agOK, .antigravityLocal, T0))] }, cells: [Cell("AG G5h", "6%", 6)]),
    .init(name: "全部关闭", enabled: [], states: { [:] }, cells: [Cell("--", "--%", nil)]),
    .init(name: "超过 100 原样显示", enabled: [.claude], states: { [.claude: st(reading([W("session", "5h", "5h", 120)], .claudeOAuth, T0))] },
          cells: [Cell("5h", "120%", 120)]),
]

@Test(arguments: menubarCases)
func 菜单栏_按顺序中第一个开启的家与其窗口生成格子并在出问题时变暗(_ c: MenubarCase) {   // 2026-12-16 改写：原名"菜单栏_按所选agent与窗口生成格子并在出问题时变暗"
    var settings = AppSettings()
    settings.agentOrder = c.order
    settings.enabledAgents = c.enabled
    settings.menubarWindows = c.windows
    let model = Menubar.model(settings: settings, states: c.states())
    let expected = MenubarModel(cells: c.cells.map { MenubarCell(label: $0.label, value: $0.value, percent: $0.percent, isAlert: $0.alert) },
                                dimmed: c.dimmed)
    #expect(model == expected)
}

struct OptionCase: Sendable, CustomTestStringConvertible {
    let name: String, agent: AgentID
    let reading: @Sendable () -> AgentReading?
    let current: String
    let expected: [(String, String)]
    var testDescription: String { name }
}
let optionCases: [OptionCase] = [
    .init(name: "DeepSeek 只有余额", agent: .deepseek, reading: { nil }, current: "balance", expected: [("balance", "余额")]),
    .init(name: "DeepSeek 存了无效选择", agent: .deepseek, reading: { nil }, current: "all",
          expected: [("balance", "余额"), ("all", "当前选择（暂无数据）")]),
    .init(name: "Codex 有读数", agent: .codex, reading: { reading(codexOK, .codexAPI, T0) }, current: "all",
          expected: [("all", "全部"), ("rate_limit.18000", "5h"), ("rate_limit.604800", "周")]),
    .init(name: "Codex 无读数_保留当前选择", agent: .codex, reading: { nil }, current: "rate_limit.18000",
          expected: [("all", "全部"), ("rate_limit.18000", "当前选择（暂无数据）")]),
    .init(name: "Claude 所选单模型已消失", agent: .claude, reading: { reading(claudeNew, .claudeOAuth, T0) }, current: "weekly_scoped.2",
          expected: [("all", "全部"), ("session", "5h"), ("weekly_all", "周"), ("weekly_scoped", "Fable"), ("weekly_scoped.2", "当前选择（暂无数据）")]),
    .init(name: "Antigravity 四个窗口", agent: .antigravity, reading: { reading(agOK, .antigravityLocal, T0) }, current: "gemini-5h",
          expected: [("all", "全部"), ("gemini-5h", "Gemini 5h"), ("gemini-weekly", "Gemini 周"), ("3p-5h", "Claude and GPT 5h"), ("3p-weekly", "Claude and GPT 周")]),
]

@Test(arguments: optionCases)
func 菜单栏窗口选项_按该家实际窗口给出并保留无数据的当前选择(_ c: OptionCase) {
    let options = Menubar.windowOptions(for: c.agent, reading: c.reading(), current: c.current)
    #expect(options == c.expected.map { MenubarWindowOption(id: $0.0, title: $0.1) })
}
