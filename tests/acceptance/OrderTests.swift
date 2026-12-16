// 置顶与手动排序（BRIEF 第一部分 P1–P9；INTERFACE 3.10 顺序接口与存储、3.12 菜单栏取家、3.17 排序与开关规则）。
// 用语："V" 指 visibleAgents（弹窗显示的家，按顺序）；"菜单栏那家" 指 Menubar.effectiveAgent（顺序中第一个开启的家）。
import Testing
import Foundation
@testable import UsageCore

let defaultOrder: [AgentID] = [.claude, .codex, .deepseek, .antigravity]
let allAgents: Set<AgentID> = [.claude, .codex, .deepseek, .antigravity]

/// 指定顺序与开启集合的设置；刷新间隔与菜单栏窗口取非默认值，便于断言"其余设置不变"。
func orderedSettings(_ order: [AgentID], _ enabled: Set<AgentID>) -> AppSettings {
    var s = AppSettings()
    s.refreshIntervalSeconds = 600
    s.menubarWindows = ["claude": "weekly_all", "codex": "all"]
    s.agentOrder = order
    s.enabledAgents = enabled
    return s
}
func rawNames(_ agents: [AgentID]) -> String { "[" + agents.map(\.rawValue).joined(separator: ",") + "]" }

/// 四家的全部 24 种先后。
func allOrders() -> [[AgentID]] {
    func permute(_ rest: [AgentID]) -> [[AgentID]] {
        if rest.isEmpty { return [[]] }
        return rest.indices.flatMap { i -> [[AgentID]] in
            var others = rest
            let head = others.remove(at: i)
            return permute(others).map { [head] + $0 }
        }
    }
    return permute(defaultOrder)
}
/// 四家的全部 16 种开启组合。
func allEnabledSets() -> [Set<AgentID>] {
    (0..<16).map { mask in Set(defaultOrder.indices.filter { mask & (1 << $0) != 0 }.map { defaultOrder[$0] }) }
}

struct OrderMove: Sendable, CustomStringConvertible {
    let action: OrderAction, agent: AgentID
    init(_ action: OrderAction, _ agent: AgentID) { self.action = action; self.agent = agent }
    var description: String { "\(action.rawValue) \(agent.rawValue)" }
}

// MARK: - 排序按钮（P1，3.17）

@Test
func 排序按钮_槽位从左到右为置顶上移下移且说明文字逐字一致() {
    #expect(OrderAction.allCases == [.pin, .moveUp, .moveDown])
    #expect(OrderAction.allCases.map(\.title) == ["置顶", "上移", "下移"])
}

struct ButtonsCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let expected: [AgentID: [OrderAction]]
    var testDescription: String { name }
}
let buttonsCases: [ButtonsCase] = [
    .init(name: "四家全开且默认先后_第一位只有下移_最后一位只有置顶与上移_中间两家三项都有", order: defaultOrder, enabled: allAgents,
          expected: [.claude: [.moveDown], .codex: [.pin, .moveUp, .moveDown], .deepseek: [.pin, .moveUp, .moveDown], .antigravity: [.pin, .moveUp]]),
    .init(name: "只开Codex一家_四家都没有按钮", order: defaultOrder, enabled: [.codex],
          expected: [.claude: [], .codex: [], .deepseek: [], .antigravity: []]),
    .init(name: "一家都没开_四家都没有按钮", order: defaultOrder, enabled: [],
          expected: [.claude: [], .codex: [], .deepseek: [], .antigravity: []]),
    .init(name: "首末位按开启的家计算_排在关闭的家之后的第一位只有下移_关闭的家没有按钮",
          order: [.deepseek, .claude, .codex, .antigravity], enabled: [.claude, .codex],
          expected: [.deepseek: [], .claude: [.moveDown], .codex: [.pin, .moveUp], .antigravity: []]),
]

@Test(arguments: buttonsCases)
func 排序按钮_每家只给出所在位置适用的按钮(_ c: ButtonsCase) {
    let s = orderedSettings(c.order, c.enabled)
    let actual = Dictionary(uniqueKeysWithValues: defaultOrder.map { ($0, s.orderActions(for: $0)) })
    #expect(actual == c.expected)
}

// MARK: - 排序操作（P2、P3，3.17）

struct MoveCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let move: OrderMove
    let expectedOrder: [AgentID]
    let menubar: AgentID
    var testDescription: String { name }
}
let appliedMoveCases: [MoveCase] = [
    .init(name: "置顶最后一位Antigravity_移到最前且菜单栏改为它", order: defaultOrder, enabled: allAgents, move: OrderMove(.pin, .antigravity),
          expectedOrder: [.antigravity, .claude, .codex, .deepseek], menubar: .antigravity),
    .init(name: "上移第三位DeepSeek_与第二位对调且菜单栏不变", order: defaultOrder, enabled: allAgents, move: OrderMove(.moveUp, .deepseek),
          expectedOrder: [.claude, .deepseek, .codex, .antigravity], menubar: .claude),
    .init(name: "上移第二位Codex到第一位_等同置顶且菜单栏改为它", order: defaultOrder, enabled: allAgents, move: OrderMove(.moveUp, .codex),
          expectedOrder: [.codex, .claude, .deepseek, .antigravity], menubar: .codex),
    .init(name: "下移第一位Claude_等同置顶第二位且菜单栏改为Codex", order: defaultOrder, enabled: allAgents, move: OrderMove(.moveDown, .claude),
          expectedOrder: [.codex, .claude, .deepseek, .antigravity], menubar: .codex),
    .init(name: "下移第三位DeepSeek_与最后一位对调且菜单栏不变", order: defaultOrder, enabled: allAgents, move: OrderMove(.moveDown, .deepseek),
          expectedOrder: [.claude, .codex, .antigravity, .deepseek], menubar: .claude),
    .init(name: "置顶时排到所有关闭的家前面_其余含关闭的家先后不变", order: defaultOrder, enabled: [.codex, .antigravity], move: OrderMove(.pin, .antigravity),
          expectedOrder: [.antigravity, .claude, .codex, .deepseek], menubar: .antigravity),
    .init(name: "最前是关闭的家时上移第二位_移到整个顺序最前而非只与第一位互换下标", order: defaultOrder, enabled: [.codex, .deepseek, .antigravity],
          move: OrderMove(.moveUp, .deepseek), expectedOrder: [.deepseek, .claude, .codex, .antigravity], menubar: .deepseek),
]

@Test(arguments: appliedMoveCases)
func 排序操作_适用时返回true_顺序按规则改变其余设置不变且菜单栏随第一位(_ c: MoveCase) {
    let before = orderedSettings(c.order, c.enabled)
    var after = before
    let applied = after.applyOrderAction(c.move.action, to: c.move.agent)
    #expect(applied)
    #expect(after.agentOrder == c.expectedOrder)
    #expect(after.enabledAgents == before.enabledAgents)
    #expect(after.menubarWindows == before.menubarWindows)
    #expect(after.refreshIntervalSeconds == before.refreshIntervalSeconds)
    #expect(Menubar.effectiveAgent(settings: after) == c.menubar)
}

struct RejectedMoveCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let move: OrderMove
    var testDescription: String { name }
}
let rejectedMoveCases: [RejectedMoveCase] = [
    .init(name: "置顶第一位", order: defaultOrder, enabled: allAgents, move: OrderMove(.pin, .claude)),
    .init(name: "上移第一位", order: defaultOrder, enabled: allAgents, move: OrderMove(.moveUp, .claude)),
    .init(name: "下移最后一位", order: defaultOrder, enabled: allAgents, move: OrderMove(.moveDown, .antigravity)),
    .init(name: "置顶未开启的家", order: defaultOrder, enabled: [.claude, .codex], move: OrderMove(.pin, .deepseek)),
    .init(name: "只开一家时置顶这一家", order: defaultOrder, enabled: [.codex], move: OrderMove(.pin, .codex)),
    .init(name: "一家都没开时下移", order: defaultOrder, enabled: [], move: OrderMove(.moveDown, .claude)),
    .init(name: "置顶第一位而它前面有关闭的家_不挪到关闭的家前面", order: [.deepseek, .claude, .codex, .antigravity], enabled: [.claude, .codex],
          move: OrderMove(.pin, .claude)),
    .init(name: "下移最后一位而它后面有关闭的家_不与关闭的家互换", order: defaultOrder, enabled: [.claude, .codex], move: OrderMove(.moveDown, .codex)),
]

@Test(arguments: rejectedMoveCases)
func 排序操作_不适用时返回false且设置整体不变(_ c: RejectedMoveCase) {
    let before = orderedSettings(c.order, c.enabled)
    var after = before
    let applied = after.applyOrderAction(c.move.action, to: c.move.agent)
    #expect(applied == false)
    #expect(after.agentOrder == before.agentOrder)
    #expect(after == before)
}

struct RepeatCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let act: @Sendable (inout AppSettings) -> Bool
    var testDescription: String { name }
}
let repeatCases: [RepeatCase] = [
    .init(name: "连续两次置顶Antigravity", order: defaultOrder, enabled: allAgents) { $0.applyOrderAction(.pin, to: .antigravity) },
    .init(name: "只开Codex时连续两次开启Claude", order: defaultOrder, enabled: [.codex]) { $0.setEnabled(true, for: .claude) },
]

@Test(arguments: repeatCases)
func 重复同一操作_第二次返回false且设置与第一次之后相同(_ c: RepeatCase) {
    var s = orderedSettings(c.order, c.enabled)
    let firstResult = c.act(&s)
    #expect(firstResult)
    let afterFirst = s
    let secondResult = c.act(&s)
    #expect(secondResult == false)
    #expect(s.agentOrder == afterFirst.agentOrder)
    #expect(s == afterFirst)
}

struct ReverseCase: Sendable, CustomTestStringConvertible {
    let name: String
    let enabled: Set<AgentID>
    let first: OrderMove
    let reverse: OrderMove
    let changedIndices: Set<Int>
    var testDescription: String { name }
}
let reverseCases: [ReverseCase] = [
    .init(name: "四家全开_上移第三位DeepSeek再下移它", enabled: allAgents,
          first: OrderMove(.moveUp, .deepseek), reverse: OrderMove(.moveDown, .deepseek), changedIndices: [1, 2]),
    .init(name: "Codex关闭且隔在中间_下移DeepSeek再上移它_关闭的家下标不变", enabled: [.claude, .deepseek, .antigravity],
          first: OrderMove(.moveDown, .deepseek), reverse: OrderMove(.moveUp, .deepseek), changedIndices: [2, 3]),
]

@Test(arguments: reverseCases)
func 排序操作_第一位不变时只对调两家下标_紧接反向操作恢复原设置(_ c: ReverseCase) {
    let original = orderedSettings(defaultOrder, c.enabled)
    var s = original
    let firstApplied = s.applyOrderAction(c.first.action, to: c.first.agent)
    #expect(firstApplied)
    #expect(Set(defaultOrder.indices.filter { s.agentOrder[$0] != original.agentOrder[$0] }) == c.changedIndices)
    #expect(Menubar.effectiveAgent(settings: s) == Menubar.effectiveAgent(settings: original))
    let reverseApplied = s.applyOrderAction(c.reverse.action, to: c.reverse.agent)
    #expect(reverseApplied)
    #expect(s.agentOrder == original.agentOrder)
    #expect(s == original)
}

@Test
func 排序操作_穷举全部顺序与开启组合_按钮与结果符合约定及推论() {
    var mismatches: [String] = []
    for order in allOrders() {
        for enabled in allEnabledSets() {
            let before = orderedSettings(order, enabled)
            let visible = order.filter(enabled.contains)
            for agent in defaultOrder {
                // 3.17：未开启 → []；.pin 与 .moveUp ⇔ i >= 1；.moveDown ⇔ i <= n − 2
                let i = visible.firstIndex(of: agent)
                var allowed: [OrderAction] = []
                if let i {
                    if i >= 1 { allowed += [.pin, .moveUp] }
                    if i <= visible.count - 2 { allowed.append(.moveDown) }
                }
                if before.orderActions(for: agent) != allowed {
                    mismatches.append("按钮：顺序 \(rawNames(order)) V \(rawNames(visible)) \(agent.rawValue) 应为 \(allowed)")
                }
                for action in OrderAction.allCases {
                    var after = before
                    let applied = after.applyOrderAction(action, to: agent)
                    let context = "顺序 \(rawNames(order)) V \(rawNames(visible)) \(action.rawValue) \(agent.rawValue)"
                    guard let i, allowed.contains(action) else {
                        if applied || after.agentOrder != before.agentOrder || after != before { mismatches.append("应返回 false 且不变：\(context)") }
                        continue
                    }
                    // 推论：新的 V
                    var newVisible = visible
                    switch action {
                    case .pin: newVisible.remove(at: i); newVisible.insert(agent, at: 0)
                    case .moveUp: newVisible.swapAt(i - 1, i)
                    case .moveDown: newVisible.swapAt(i, i + 1)
                    }
                    // 推论：第一位易主 → 新第一位在 agentOrder[0]，其余（含关闭的家）相对先后不变；
                    //       第一位不变 → 只有对调的两家互换下标，关闭的家下标不变
                    var expectedOrder = order
                    if newVisible[0] != visible[0] {
                        expectedOrder = [newVisible[0]] + order.filter { $0 != newVisible[0] }
                    } else {
                        let swapped = zip(visible, newVisible).filter { $0.0 != $0.1 }.map(\.0)
                        expectedOrder.swapAt(order.firstIndex(of: swapped[0])!, order.firstIndex(of: swapped[1])!)
                    }
                    if !applied || after.agentOrder != expectedOrder || after.visibleAgents != newVisible
                        || after.enabledAgents != before.enabledAgents || after.menubarWindows != before.menubarWindows
                        || after.refreshIntervalSeconds != before.refreshIntervalSeconds
                        || Menubar.effectiveAgent(settings: after) != newVisible.first {
                        mismatches.append("结果：\(context) → \(rawNames(after.agentOrder))，应为 \(rawNames(expectedOrder))")
                    }
                }
            }
        }
    }
    #expect(mismatches.isEmpty, "共 \(mismatches.count) 处不符，前 10 处：\n\(mismatches.prefix(10).joined(separator: "\n"))")
}

struct MenubarSwitchCase: Sendable, CustomTestStringConvertible {
    let name: String
    let move: OrderMove
    var testDescription: String { name }
}
let menubarSwitchCases: [MenubarSwitchCase] = [
    .init(name: "置顶Codex", move: OrderMove(.pin, .codex)),
    .init(name: "上移排第二的Codex", move: OrderMove(.moveUp, .codex)),
    .init(name: "下移排第一的Claude", move: OrderMove(.moveDown, .claude)),
]

@Test(arguments: menubarSwitchCases)
func 排序使第一位易主_菜单栏立即显示新第一位且窗口沿用该家的菜单栏窗口设置(_ c: MenubarSwitchCase) {
    var s = AppSettings()
    s.enabledAgents = allAgents
    s.menubarWindows = ["claude": "session", "codex": "all"]
    let states: [AgentID: AgentState] = [.claude: st(reading(claudeNew, .claudeOAuth, T0)), .codex: st(reading(codexOK, .codexAPI, T0)),
                                         .deepseek: AgentState(), .antigravity: st(reading(agOK, .antigravityLocal, T0))]
    #expect(Menubar.model(settings: s, states: states)
            == MenubarModel(cells: [MenubarCell(label: "5h", value: "20%", percent: 20, isAlert: false)], dimmed: false))
    let applied = s.applyOrderAction(c.move.action, to: c.move.agent)
    #expect(applied)
    #expect(Menubar.model(settings: s, states: states)
            == MenubarModel(cells: [MenubarCell(label: "CX 5h", value: "37%", percent: 37, isAlert: false),
                                    MenubarCell(label: "周", value: "12%", percent: 12, isAlert: false)], dimmed: false))
}

// MARK: - 设置页启用开关（P5、P9，3.17）

enum ToggleStep: Sendable, CustomStringConvertible {
    case on(AgentID), off(AgentID)
    func apply(to s: inout AppSettings) -> Bool {
        switch self {
        case .on(let agent): return s.setEnabled(true, for: agent)
        case .off(let agent): return s.setEnabled(false, for: agent)
        }
    }
    var description: String {
        switch self {
        case .on(let agent): return "开启 \(agent.rawValue)"
        case .off(let agent): return "关闭 \(agent.rawValue)"
        }
    }
}
struct ToggleCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let steps: [ToggleStep]
    let expectedOrder: [AgentID]
    let expectedVisible: [AgentID]
    let menubar: AgentID?
    var testDescription: String { name }
}
/// 依次执行开关步骤（每步都应返回 true），再核对顺序、弹窗显示的家、开启集合、菜单栏那家，以及其余设置不变。
func checkToggles(_ c: ToggleCase) {
    let before = orderedSettings(c.order, c.enabled)
    var s = before
    for step in c.steps {
        let changed = step.apply(to: &s)
        #expect(changed, "\(step) 应返回 true")
    }
    #expect(s.agentOrder == c.expectedOrder)
    #expect(s.visibleAgents == c.expectedVisible)
    #expect(s.enabledAgents == Set(c.expectedVisible))
    #expect(Menubar.effectiveAgent(settings: s) == c.menubar)
    #expect(s.menubarWindows == before.menubarWindows)
    #expect(s.refreshIntervalSeconds == before.refreshIntervalSeconds)
}

let toggleCases: [ToggleCase] = [
    .init(name: "只开Codex时开启排在它前面的Claude_Codex移到最前菜单栏仍为Codex_Claude排第二", order: defaultOrder, enabled: [.codex],
          steps: [.on(.claude)], expectedOrder: [.codex, .claude, .deepseek, .antigravity], expectedVisible: [.codex, .claude], menubar: .codex),
    .init(name: "只开Codex时开启排在它后面的Antigravity_顺序不变", order: defaultOrder, enabled: [.codex],
          steps: [.on(.antigravity)], expectedOrder: defaultOrder, expectedVisible: [.codex, .antigravity], menubar: .codex),
    .init(name: "只开DeepSeek时依次开启Claude与Codex_得到DeepSeek Claude Codex", order: defaultOrder, enabled: [.deepseek],
          steps: [.on(.claude), .on(.codex)], expectedOrder: [.deepseek, .claude, .codex, .antigravity],
          expectedVisible: [.deepseek, .claude, .codex], menubar: .deepseek),
    .init(name: "关闭的家穿插时开启排在菜单栏那家前面的家_只有菜单栏那家移到最前", order: [.claude, .antigravity, .codex, .deepseek], enabled: [.codex],
          steps: [.on(.claude)], expectedOrder: [.codex, .claude, .antigravity, .deepseek], expectedVisible: [.codex, .claude], menubar: .codex),
    .init(name: "一家都没开时开启Antigravity_顺序不变且菜单栏显示它", order: defaultOrder, enabled: [],
          steps: [.on(.antigravity)], expectedOrder: defaultOrder, expectedVisible: [.antigravity], menubar: .antigravity),
    .init(name: "四家全开时关闭排第一的Claude_顺序不变菜单栏改为Codex", order: defaultOrder, enabled: allAgents,
          steps: [.off(.claude)], expectedOrder: defaultOrder, expectedVisible: [.codex, .deepseek, .antigravity], menubar: .codex),
    .init(name: "四家全开时关闭DeepSeek_菜单栏仍为Claude", order: defaultOrder, enabled: allAgents,
          steps: [.off(.deepseek)], expectedOrder: defaultOrder, expectedVisible: [.claude, .codex, .antigravity], menubar: .claude),
    .init(name: "关闭排第一的家_菜单栏显示顺序中下一个开启的家而非默认先后中的", order: [.claude, .antigravity, .codex, .deepseek],
          enabled: [.claude, .antigravity, .codex], steps: [.off(.claude)], expectedOrder: [.claude, .antigravity, .codex, .deepseek],
          expectedVisible: [.antigravity, .codex], menubar: .antigravity),
    .init(name: "只开一家时关闭它_菜单栏不显示任何家", order: defaultOrder, enabled: [.codex],
          steps: [.off(.codex)], expectedOrder: defaultOrder, expectedVisible: [], menubar: nil),
]

@Test(arguments: toggleCases)
func 开关_开启或关闭一家后顺序弹窗与菜单栏符合规则(_ c: ToggleCase) {
    checkToggles(c)
}

struct NoopToggleCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let step: ToggleStep
    var testDescription: String { name }
}
let noopToggleCases: [NoopToggleCase] = [
    .init(name: "对已开启的Codex再开启", order: defaultOrder, enabled: allAgents, step: .on(.codex)),
    .init(name: "对已关闭的DeepSeek再关闭", order: defaultOrder, enabled: [.claude, .codex], step: .off(.deepseek)),
    .init(name: "一家都没开时关闭Claude", order: defaultOrder, enabled: [], step: .off(.claude)),
    .init(name: "对排在关闭的家之后的菜单栏那家再开启_不挪到最前", order: [.deepseek, .claude, .codex, .antigravity], enabled: [.claude, .codex],
          step: .on(.claude)),
]

@Test(arguments: noopToggleCases)
func 开关_状态未变的调用返回false且设置整体不变(_ c: NoopToggleCase) {
    let before = orderedSettings(c.order, c.enabled)
    var after = before
    let changed = c.step.apply(to: &after)
    #expect(changed == false)
    #expect(after.agentOrder == before.agentOrder)
    #expect(after == before)
}

let roundTripToggleCases: [ToggleCase] = [
    .init(name: "四家全开时关闭再开启DeepSeek_恢复原设置", order: defaultOrder, enabled: allAgents,
          steps: [.off(.deepseek), .on(.deepseek)], expectedOrder: defaultOrder, expectedVisible: defaultOrder, menubar: .claude),
    .init(name: "只开Codex时关闭再开启它_恢复原设置", order: defaultOrder, enabled: [.codex],
          steps: [.off(.codex), .on(.codex)], expectedOrder: defaultOrder, expectedVisible: [.codex], menubar: .codex),
    .init(name: "例外_关闭再开启菜单栏那家且还有其他开启的家_原第二位留在菜单栏该家排第二", order: defaultOrder, enabled: [.claude, .deepseek],
          steps: [.off(.claude), .on(.claude)], expectedOrder: [.deepseek, .claude, .codex, .antigravity],
          expectedVisible: [.deepseek, .claude], menubar: .deepseek),
    .init(name: "只开Codex时开启再关闭Claude_弹窗与菜单栏恢复_顺序保持Codex移到最前后的先后", order: defaultOrder, enabled: [.codex],
          steps: [.on(.claude), .off(.claude)], expectedOrder: [.codex, .claude, .deepseek, .antigravity], expectedVisible: [.codex], menubar: .codex),
    .init(name: "只开Codex时开启再关闭Antigravity_完全恢复", order: defaultOrder, enabled: [.codex],
          steps: [.on(.antigravity), .off(.antigravity)], expectedOrder: defaultOrder, expectedVisible: [.codex], menubar: .codex),
]

@Test(arguments: roundTripToggleCases)
func 开关_同一家先关后开或先开后关_按推论恢复及唯一例外(_ c: ToggleCase) {
    checkToggles(c)
}

struct ClosedReorderCase: Sendable, CustomTestStringConvertible {
    let row: Int
    let closed: AgentID
    let moves: [OrderMove]
    let beforeReopen: [AgentID]
    let afterReopen: [AgentID]
    let menubar: AgentID
    var testDescription: String { "情形表第 \(row) 行：关闭 \(closed.rawValue)，期间 \(moves)" }
}
let closedReorderCases: [ClosedReorderCase] = [
    .init(row: 1, closed: .claude, moves: [], beforeReopen: [.claude, .codex, .deepseek, .antigravity],
          afterReopen: [.codex, .claude, .deepseek, .antigravity], menubar: .codex),
    .init(row: 2, closed: .claude, moves: [OrderMove(.pin, .antigravity)], beforeReopen: [.antigravity, .claude, .codex, .deepseek],
          afterReopen: [.antigravity, .claude, .codex, .deepseek], menubar: .antigravity),
    .init(row: 3, closed: .claude, moves: [OrderMove(.moveUp, .deepseek)], beforeReopen: [.deepseek, .claude, .codex, .antigravity],
          afterReopen: [.deepseek, .claude, .codex, .antigravity], menubar: .deepseek),
    .init(row: 4, closed: .claude, moves: [OrderMove(.moveDown, .codex)], beforeReopen: [.deepseek, .claude, .codex, .antigravity],
          afterReopen: [.deepseek, .claude, .codex, .antigravity], menubar: .deepseek),
    .init(row: 5, closed: .deepseek, moves: [OrderMove(.moveUp, .antigravity)], beforeReopen: [.claude, .antigravity, .deepseek, .codex],
          afterReopen: [.claude, .antigravity, .deepseek, .codex], menubar: .claude),
    .init(row: 6, closed: .codex, moves: [OrderMove(.moveDown, .deepseek)], beforeReopen: [.claude, .codex, .antigravity, .deepseek],
          afterReopen: [.claude, .codex, .antigravity, .deepseek], menubar: .claude),
    .init(row: 7, closed: .claude, moves: [OrderMove(.moveUp, .deepseek), OrderMove(.moveDown, .deepseek)],
          beforeReopen: [.codex, .deepseek, .claude, .antigravity], afterReopen: [.codex, .deepseek, .claude, .antigravity], menubar: .codex),
]

@Test(arguments: closedReorderCases)
func 关闭某家期间排序再重新开启_顺序与菜单栏符合情形表(_ c: ClosedReorderCase) {
    var s = orderedSettings(defaultOrder, allAgents)
    let closedOK = s.setEnabled(false, for: c.closed)
    #expect(closedOK)
    for move in c.moves {
        let applied = s.applyOrderAction(move.action, to: move.agent)
        #expect(applied, "\(move) 应返回 true")
    }
    #expect(s.agentOrder == c.beforeReopen)
    #expect(s.visibleAgents == c.beforeReopen.filter { $0 != c.closed })
    #expect(Menubar.effectiveAgent(settings: s) == c.menubar)
    let reopenedOK = s.setEnabled(true, for: c.closed)
    #expect(reopenedOK)
    #expect(s.agentOrder == c.afterReopen)
    #expect(s.visibleAgents == c.afterReopen)
    #expect(Menubar.effectiveAgent(settings: s) == c.menubar)
}

@Test
func 开关_穷举全部顺序与开启组合_按分支改写且菜单栏只在约定情形改变() {
    var mismatches: [String] = []
    for order in allOrders() {
        for enabled in allEnabledSets() {
            let before = orderedSettings(order, enabled)
            let visible = order.filter(enabled.contains)
            let menubar = visible.first
            for agent in defaultOrder {
                for turnOn in [true, false] {
                    var after = before
                    let changed = after.setEnabled(turnOn, for: agent)
                    let context = "顺序 \(rawNames(order)) V \(rawNames(visible)) \(turnOn ? "开启" : "关闭") \(agent.rawValue)"
                    if turnOn == enabled.contains(agent) {
                        if changed || after.agentOrder != before.agentOrder || after != before { mismatches.append("应返回 false 且不变：\(context)") }
                        continue
                    }
                    // 3.17 分支
                    var expectedOrder = order
                    var expectedEnabled = enabled
                    if turnOn {
                        expectedEnabled.insert(agent)
                        if let m = menubar, order.firstIndex(of: agent)! < order.firstIndex(of: m)! {
                            expectedOrder = [m] + order.filter { $0 != m }
                        }
                    } else {
                        expectedEnabled.remove(agent)
                    }
                    // 推论：菜单栏那家只在关闭它、或一家都未开启时开启某家才改变；开启后 V 为 [M] 加其余开启的家按原顺序
                    let expectedMenubar: AgentID?
                    let expectedVisible: [AgentID]
                    if turnOn, let m = menubar {
                        expectedMenubar = m
                        expectedVisible = [m] + order.filter { $0 != m && expectedEnabled.contains($0) }
                    } else if turnOn {
                        expectedMenubar = agent
                        expectedVisible = [agent]
                    } else {
                        expectedMenubar = agent == menubar ? visible.dropFirst().first : menubar
                        expectedVisible = visible.filter { $0 != agent }
                    }
                    if !changed || after.agentOrder != expectedOrder || after.enabledAgents != expectedEnabled
                        || after.visibleAgents != expectedVisible || Menubar.effectiveAgent(settings: after) != expectedMenubar
                        || after.menubarWindows != before.menubarWindows || after.refreshIntervalSeconds != before.refreshIntervalSeconds {
                        mismatches.append("结果：\(context) → \(rawNames(after.agentOrder))，应为 \(rawNames(expectedOrder))")
                    }
                }
            }
        }
    }
    #expect(mismatches.isEmpty, "共 \(mismatches.count) 处不符，前 10 处：\n\(mismatches.prefix(10).joined(separator: "\n"))")
}

// MARK: - 顺序接口与菜单栏取家（3.10、3.12）

struct AssignCase: Sendable, CustomTestStringConvertible {
    let name: String
    let assigned: [AgentID]?
    let expected: [AgentID]
    var testDescription: String { name }
}
let assignCases: [AssignCase] = [
    .init(name: "新建设置未赋值_默认先后", assigned: nil, expected: defaultOrder),
    .init(name: "赋空数组_读回默认先后", assigned: [], expected: defaultOrder),
    .init(name: "只赋Antigravity_其余三家按默认先后补在后面", assigned: [.antigravity], expected: [.antigravity, .claude, .codex, .deepseek]),
    .init(name: "Codex重复且缺两家_保留第一次出现并补齐", assigned: [.codex, .codex, .deepseek], expected: [.codex, .deepseek, .claude, .antigravity]),
    .init(name: "四家完整排列_原样保留", assigned: [.deepseek, .antigravity, .claude, .codex], expected: [.deepseek, .antigravity, .claude, .codex]),
    .init(name: "五项含后出现的重复_去掉重复保留首次位置", assigned: [.claude, .antigravity, .claude, .codex, .antigravity],
          expected: [.claude, .antigravity, .codex, .deepseek]),
]

@Test(arguments: assignCases)
func 顺序赋值_去重并按默认先后补齐_读出恒为四家各一次(_ c: AssignCase) {
    var s = AppSettings()
    if let assigned = c.assigned { s.agentOrder = assigned }
    #expect(s.agentOrder == c.expected)
}

struct VisibleCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let expected: [AgentID]
    var testDescription: String { name }
}
let visibleCases: [VisibleCase] = [
    .init(name: "开启Codex与DeepSeek_按顺序DeepSeek在前", order: [.deepseek, .claude, .codex, .antigravity], enabled: [.codex, .deepseek],
          expected: [.deepseek, .codex]),
    .init(name: "一家都没开_为空", order: [.deepseek, .claude, .codex, .antigravity], enabled: [], expected: []),
    .init(name: "四家全开_即完整顺序", order: [.antigravity, .deepseek, .codex, .claude], enabled: allAgents,
          expected: [.antigravity, .deepseek, .codex, .claude]),
]

@Test(arguments: visibleCases)
func 弹窗显示的家_只列开启的家并保持顺序(_ c: VisibleCase) {
    #expect(orderedSettings(c.order, c.enabled).visibleAgents == c.expected)
}

struct EffectiveAgentCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let expected: AgentID?
    var testDescription: String { name }
}
let effectiveAgentCases: [EffectiveAgentCase] = [
    .init(name: "关闭的家排在前面_取顺序中第一个开启的Antigravity", order: [.deepseek, .antigravity, .claude, .codex],
          enabled: [.antigravity, .codex], expected: .antigravity),
    .init(name: "默认先后开启Codex与Antigravity_取Codex", order: defaultOrder, enabled: [.codex, .antigravity], expected: .codex),
    .init(name: "一家都没开_不显示任何家", order: defaultOrder, enabled: [], expected: nil),
]

@Test(arguments: effectiveAgentCases)
func 菜单栏显示的家_取顺序中第一个开启的家(_ c: EffectiveAgentCase) {
    #expect(Menubar.effectiveAgent(settings: orderedSettings(c.order, c.enabled)) == c.expected)
}

// MARK: - 编码与解码（3.10）

struct EncodeCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let menubarKeyValue: String
    var testDescription: String { name }
}
let encodeCases: [EncodeCase] = [
    .init(name: "有开启的家_写入菜单栏显示的Claude", order: [.deepseek, .claude, .codex, .antigravity], enabled: [.claude, .codex], menubarKeyValue: "claude"),
    .init(name: "一家都没开_写入顺序第一家DeepSeek", order: [.deepseek, .claude, .codex, .antigravity], enabled: [], menubarKeyValue: "deepseek"),
    .init(name: "顺序前三家都关闭_写入唯一开启的DeepSeek", order: [.antigravity, .claude, .codex, .deepseek], enabled: [.deepseek], menubarKeyValue: "deepseek"),
]

@Test(arguments: encodeCases)
func 设置编码_按先后写入顺序并写入菜单栏那家_再解码相等(_ c: EncodeCase) throws {
    let settings = orderedSettings(c.order, c.enabled)
    let data = try JSONEncoder().encode(settings)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["agentOrder"] as? [String] == c.order.map(\.rawValue))
    #expect(object["menubarAgent"] as? String == c.menubarKeyValue)
    let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
    #expect(decoded.agentOrder == c.order)
    #expect(decoded == settings)
}

struct OrderDecodeCase: Sendable, CustomTestStringConvertible {
    let name: String
    let text: String
    let expected: [AgentID]
    var testDescription: String { name }
}
let orderDecodeCases: [OrderDecodeCase] = [
    .init(name: "0点3点0格式_原菜单栏家Codex排第一其余按默认先后", text: #"{"menubarAgent":"codex","enabledAgents":["codex","deepseek"]}"#,
          expected: [.codex, .claude, .deepseek, .antigravity]),
    .init(name: "0点3点0格式且菜单栏家未知_默认先后", text: #"{"menubarAgent":"kimi"}"#, expected: defaultOrder),
    .init(name: "0点3点0格式且菜单栏键为数字_默认先后", text: #"{"menubarAgent":5}"#, expected: defaultOrder),
    .init(name: "有完整顺序_按顺序且不看菜单栏键", text: #"{"agentOrder":["deepseek","claude","codex","antigravity"],"menubarAgent":"codex"}"#,
          expected: [.deepseek, .claude, .codex, .antigravity]),
    .init(name: "顺序只有一家_不看菜单栏键并按默认先后补齐", text: #"{"agentOrder":["codex"],"menubarAgent":"deepseek"}"#,
          expected: [.codex, .claude, .deepseek, .antigravity]),
    .init(name: "顺序含未知名非字符串null与重复_丢弃后归一", text: #"{"agentOrder":["antigravity","kimi",3,null,"antigravity","codex"]}"#,
          expected: [.antigravity, .codex, .claude, .deepseek]),
    .init(name: "顺序为空数组_由菜单栏键推出", text: #"{"agentOrder":[],"menubarAgent":"deepseek"}"#, expected: [.deepseek, .claude, .codex, .antigravity]),
    .init(name: "顺序为字符串_由菜单栏键推出", text: #"{"agentOrder":"codex","menubarAgent":"deepseek"}"#, expected: [.deepseek, .claude, .codex, .antigravity]),
    .init(name: "顺序只有未知名_由菜单栏键推出", text: #"{"agentOrder":["kimi"],"menubarAgent":"deepseek"}"#, expected: [.deepseek, .claude, .codex, .antigravity]),
    .init(name: "顺序只有数字与null_由菜单栏键推出", text: #"{"agentOrder":[1,2,null],"menubarAgent":"codex"}"#, expected: [.codex, .claude, .deepseek, .antigravity]),
    .init(name: "顺序为null且无菜单栏键_默认先后", text: #"{"agentOrder":null}"#, expected: defaultOrder),
    .init(name: "顺序为null_由菜单栏键推出", text: #"{"agentOrder":null,"menubarAgent":"antigravity"}"#, expected: [.antigravity, .claude, .codex, .deepseek]),
]

@Test(arguments: orderDecodeCases)
func 设置解码_顺序键可用时用之否则由菜单栏键推出(_ c: OrderDecodeCase) throws {
    let decoded = try JSONDecoder().decode(AppSettings.self, from: json(c.text))
    #expect(decoded.agentOrder == c.expected)
}

// MARK: - 升级、回退与持久化（P4、P7、P8，3.10）

struct UpgradeCase: Sendable, CustomTestStringConvertible {
    let name: String
    let stored: String
    let expected: @Sendable () -> AppSettings
    let menubar: AgentID
    var testDescription: String { name }
}
let upgradeCases: [UpgradeCase] = [
    .init(name: "典型0点3点0设置_菜单栏Claude四家全开三家选全部_升级后默认先后且菜单栏仍为Claude",
          stored: #"{"refreshIntervalSeconds":180,"menubarAgent":"claude","enabledAgents":["claude","codex","deepseek","antigravity"],"menubarWindows":{"claude":"all","codex":"all","antigravity":"all"}}"#,
          expected: { settingsWith { $0.agentOrder = [.claude, .codex, .deepseek, .antigravity]; $0.enabledAgents = allAgents
              $0.menubarWindows = ["claude": "all", "codex": "all", "antigravity": "all"] } },
          menubar: .claude),
    .init(name: "菜单栏所选的Antigravity已关闭_它排第一但菜单栏仍为0点3点0显示的Codex",
          stored: #"{"refreshIntervalSeconds":300,"menubarAgent":"antigravity","enabledAgents":["codex","deepseek"],"menubarWindows":{}}"#,
          expected: { settingsWith { $0.refreshIntervalSeconds = 300; $0.agentOrder = [.antigravity, .claude, .codex, .deepseek]; $0.enabledAgents = [.codex, .deepseek] } },
          menubar: .codex),
]

@Test(arguments: upgradeCases) @MainActor
func 从0点3点0升级_经设置存储加载_原菜单栏家排第一且菜单栏不变并立即写回顺序(_ c: UpgradeCase) throws {
    let suite = Suite(); defer { suite.remove() }
    suite.defaults.set(json(c.stored), forKey: SettingsStore.key)
    let store = SettingsStore(defaults: suite.defaults, detectLoggedIn: { Issue.record("已有设置时不应检测登录"); return [] })
    let expected = c.expected()
    #expect(store.settings.agentOrder == expected.agentOrder)
    #expect(store.settings == expected)
    #expect(Menubar.effectiveAgent(settings: store.settings) == c.menubar)
    let written = try #require(suite.defaults.data(forKey: SettingsStore.key))
    let object = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
    #expect(object["agentOrder"] as? [String] == expected.agentOrder.map(\.rawValue))
    #expect(object["menubarAgent"] as? String == c.menubar.rawValue)
}

/// INTERFACE 3.10"回退兼容"所述 0.3.0 的读法（验收模拟）：只认四个键、逐字段容错，menubarAgent 未知 → claude；
/// 菜单栏显示 menubarAgent（若它已开启），否则默认先后中第一个已开启的家。
func menubarAsSeenBy030(_ data: Data) -> AgentID? {
    let object = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
    let chosen = (object["menubarAgent"] as? String).flatMap(AgentID.init(rawValue:)) ?? .claude
    let enabled = Set(((object["enabledAgents"] as? [Any]) ?? []).compactMap { ($0 as? String).flatMap(AgentID.init(rawValue:)) })
    return enabled.contains(chosen) ? chosen : defaultOrder.first { enabled.contains($0) }
}
/// 0.3.0 启动时按自己的四个键重写 AppSettings.v2（INTERFACE 3.10"回退兼容"），agentOrder 随之丢失。
func rewrittenBy030(_ data: Data) throws -> Data {
    let object = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
    let kept = object.filter { ["refreshIntervalSeconds", "menubarAgent", "enabledAgents", "menubarWindows"].contains($0.key) }
    return try JSONSerialization.data(withJSONObject: kept)
}

@Test
func 从0点3点0升级_穷举菜单栏选择与开启组合_原菜单栏家排第一且菜单栏与0点3点0相同() throws {
    var mismatches: [String] = []
    for chosen in ["claude", "codex", "deepseek", "antigravity", "kimi", nil] as [String?] {
        for enabled in allEnabledSets() {
            var object: [String: Any] = ["refreshIntervalSeconds": 180, "enabledAgents": enabled.map(\.rawValue).sorted(),
                                         "menubarWindows": [String: String]()]
            if let chosen { object["menubarAgent"] = chosen }
            let data = try JSONSerialization.data(withJSONObject: object)
            let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
            let expectedOrder: [AgentID]
            if let m = chosen.flatMap(AgentID.init(rawValue:)) { expectedOrder = [m] + defaultOrder.filter { $0 != m } } else { expectedOrder = defaultOrder }
            if decoded.agentOrder != expectedOrder || Menubar.effectiveAgent(settings: decoded) != menubarAsSeenBy030(data) {
                mismatches.append("menubarAgent \(chosen ?? "缺失") 开启 \(rawNames(defaultOrder.filter(enabled.contains)))：顺序 \(rawNames(decoded.agentOrder))")
            }
        }
    }
    #expect(mismatches.isEmpty, "共 \(mismatches.count) 处不符，前 10 处：\n\(mismatches.prefix(10).joined(separator: "\n"))")
}

@Test
func 退回0点3点0_按旧版读法读新版保存的设置_菜单栏显示的家不变() throws {
    // 用户场景：四家全开，用新版置顶 Antigravity 后退回 0.3.0
    var pinned = AppSettings()
    pinned.enabledAgents = allAgents
    let pinnedOK = pinned.applyOrderAction(.pin, to: .antigravity)
    #expect(pinnedOK)
    #expect(menubarAsSeenBy030(try JSONEncoder().encode(pinned)) == .antigravity)
    // 任意顺序与开启组合：0.3.0 显示的家都等于新版最后显示的家（都未开启时两边都不显示）
    var mismatches: [String] = []
    for order in allOrders() {
        for enabled in allEnabledSets() {
            let settings = orderedSettings(order, enabled)
            let seen = menubarAsSeenBy030(try JSONEncoder().encode(settings))
            let shown = Menubar.effectiveAgent(settings: settings)
            if seen != shown {
                mismatches.append("顺序 \(rawNames(order)) V \(rawNames(order.filter(enabled.contains)))：0.3.0 显示 \(seen?.rawValue ?? "无")，新版显示 \(shown?.rawValue ?? "无")")
            }
        }
    }
    #expect(mismatches.isEmpty, "共 \(mismatches.count) 处不符，前 10 处：\n\(mismatches.prefix(10).joined(separator: "\n"))")
}

struct RollbackCase: Sendable, CustomTestStringConvertible {
    let name: String
    let order: [AgentID]
    let enabled: Set<AgentID>
    let rebuilt: [AgentID]
    let menubar: AgentID
    var testDescription: String { name }
}
let rollbackCases: [RollbackCase] = [
    .init(name: "四家全开且自定义顺序_Antigravity保留第一其余回到默认先后", order: [.antigravity, .deepseek, .claude, .codex], enabled: allAgents,
          rebuilt: [.antigravity, .claude, .codex, .deepseek], menubar: .antigravity),
    .init(name: "顺序首位已关闭_菜单栏那家Claude排到第一其余回到默认先后", order: [.deepseek, .antigravity, .claude, .codex], enabled: [.claude, .codex],
          rebuilt: [.claude, .codex, .deepseek, .antigravity], menubar: .claude),
]

@Test(arguments: rollbackCases) @MainActor
func 退回0点3点0再升级_菜单栏那家排第一其余回到默认先后且菜单栏不变(_ c: RollbackCase) throws {
    let suite = Suite(); defer { suite.remove() }
    let newer = SettingsStore(defaults: suite.defaults, detectLoggedIn: { [] })
    newer.settings = orderedSettings(c.order, c.enabled)
    let saved = try #require(suite.defaults.data(forKey: SettingsStore.key))
    suite.defaults.set(try rewrittenBy030(saved), forKey: SettingsStore.key)
    let upgradedAgain = SettingsStore(defaults: suite.defaults, detectLoggedIn: { Issue.record("已有设置时不应检测登录"); return [] })
    #expect(upgradedAgain.settings.agentOrder == c.rebuilt)
    #expect(upgradedAgain.settings.enabledAgents == c.enabled)
    #expect(Menubar.effectiveAgent(settings: upgradedAgain.settings) == c.menubar)
}

struct DefaultOrderCase: Sendable, CustomTestStringConvertible {
    let name: String
    let make: @Sendable () -> AppSettings?
    let menubar: AgentID?
    var testDescription: String { name }
}
let defaultOrderCases: [DefaultOrderCase] = [
    .init(name: "从0点2点8升级且本机还登录了Codex与Antigravity_菜单栏为Claude",
          make: { SettingsMigration.fromV1(json(v1Fixture), detected: [.codex, .antigravity]) }, menubar: .claude),
    .init(name: "新安装且本机登录了DeepSeek与Antigravity_菜单栏为DeepSeek",
          make: { SettingsMigration.firstLaunch(detected: [.deepseek, .antigravity]) }, menubar: .deepseek),
    .init(name: "新安装且本机无登录_菜单栏不显示任何家", make: { SettingsMigration.firstLaunch(detected: []) }, menubar: nil),
]

@Test(arguments: defaultOrderCases)
func 旧版迁移与新安装_顺序为默认先后且菜单栏取第一个开启的家(_ c: DefaultOrderCase) throws {
    let settings = try #require(c.make())
    #expect(settings.agentOrder == defaultOrder)
    #expect(Menubar.effectiveAgent(settings: settings) == c.menubar)
}

struct PersistCase: Sendable, CustomTestStringConvertible {
    let name: String
    let detected: Set<AgentID>
    let act: @Sendable (inout AppSettings) -> Bool
    let expectedOrder: [AgentID]
    let expectedEnabled: Set<AgentID>
    let menubar: AgentID
    var testDescription: String { name }
}
let persistCases: [PersistCase] = [
    .init(name: "四家全开时置顶Antigravity", detected: allAgents, act: { $0.applyOrderAction(.pin, to: .antigravity) },
          expectedOrder: [.antigravity, .claude, .codex, .deepseek], expectedEnabled: allAgents, menubar: .antigravity),
    .init(name: "四家全开时下移排第一的Claude", detected: allAgents, act: { $0.applyOrderAction(.moveDown, to: .claude) },
          expectedOrder: [.codex, .claude, .deepseek, .antigravity], expectedEnabled: allAgents, menubar: .codex),
    .init(name: "只开Codex时开启Claude", detected: [.codex], act: { $0.setEnabled(true, for: .claude) },
          expectedOrder: [.codex, .claude, .deepseek, .antigravity], expectedEnabled: [.codex, .claude], menubar: .codex),
    .init(name: "四家全开时关闭排第一的Claude", detected: allAgents, act: { $0.setEnabled(false, for: .claude) },
          expectedOrder: defaultOrder, expectedEnabled: [.codex, .deepseek, .antigravity], menubar: .codex),
]

@Test(arguments: persistCases) @MainActor
func 排序与开关经设置存储保存_重开后顺序开启集合与菜单栏不变(_ c: PersistCase) {
    let suite = Suite(); defer { suite.remove() }
    let detected = c.detected
    let store = SettingsStore(defaults: suite.defaults, detectLoggedIn: { detected })
    var copy = store.settings
    let changed = c.act(&copy)
    #expect(changed)
    store.settings = copy
    let reopened = SettingsStore(defaults: suite.defaults, detectLoggedIn: { Issue.record("重开时不应再检测登录"); return [] })
    #expect(reopened.settings.agentOrder == c.expectedOrder)
    #expect(reopened.settings.enabledAgents == c.expectedEnabled)
    #expect(Menubar.effectiveAgent(settings: reopened.settings) == c.menubar)
    #expect(reopened.settings == store.settings)
}
