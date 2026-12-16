// 排序、置顶与开关位置规则的穷举不变量（INTERFACE 3.17 的推论）与顺序归一、编码的边界（3.10）。
// 只断言规则的推论（可见顺序、菜单栏、关闭的家的下标、还原性），不复写实现的算法。
import Testing
import Foundation
@testable import UsageCore

/// 四家的全部 24 种先后。
private func allOrders() -> [[AgentID]] {
    func permutations(_ rest: [AgentID]) -> [[AgentID]] {
        guard !rest.isEmpty else { return [[]] }
        return rest.indices.flatMap { index -> [[AgentID]] in
            var others = rest
            let head = others.remove(at: index)
            return permutations(others).map { [head] + $0 }
        }
    }
    return permutations(AgentID.allCases)
}

/// 四家的全部 16 种开启集合。
private func allEnabledSets() -> [Set<AgentID>] {
    let agents = AgentID.allCases
    return (0..<(1 << agents.count)).map { mask in Set(agents.indices.filter { mask & (1 << $0) != 0 }.map { agents[$0] }) }
}

/// 刷新间隔与菜单栏窗口取非默认值，"其余设置不变"由整体相等的断言一并覆盖。
private func makeSettings(_ order: [AgentID], _ enabled: Set<AgentID>) -> AppSettings {
    var settings = AppSettings()
    settings.refreshIntervalSeconds = 600
    settings.menubarWindows = ["claude": "weekly_all", "codex": "all"]
    settings.agentOrder = order
    settings.enabledAgents = enabled
    return settings
}

private func names(_ agents: [AgentID]) -> String { agents.map(\.rawValue).joined(separator: ",") }

/// 把 settings 换成指定顺序后的值：用于断言"除顺序外都不变"。
private func withOrder(_ settings: AppSettings, _ order: [AgentID]) -> AppSettings {
    var copy = settings
    copy.agentOrder = order
    return copy
}

@Test func orderSpaceCoversAllPermutationsAndSubsets() {
    #expect(Set(allOrders()).count == 24)
    #expect(Set(allEnabledSets()).count == 16)
}

@Test(arguments: allOrders())
func orderAndToggleInvariantsHoldForEveryEnabledSet(_ order: [AgentID]) throws {
    var effectiveSorts = 0, enables = 0, disables = 0

    for enabled in allEnabledSets() {
        let original = makeSettings(order, enabled)
        let visible = original.visibleAgents
        let menubarAgent = Menubar.effectiveAgent(settings: original)
        #expect(original.agentOrder == order)
        #expect(visible == order.filter(enabled.contains))
        #expect(menubarAgent == visible.first)
        // 任一状态编码后再解码都相等，menubarAgent 键不干扰已有的完整顺序
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(original)) == original)

        for agent in AgentID.allCases {
            let context = Comment(rawValue: "顺序 [\(names(order))]，开启 [\(names(visible))]，对象 \(agent.rawValue)")
            let position = visible.firstIndex(of: agent)

            // 按钮集合：只由该家在开启的家中的位置决定
            var expectedActions: [OrderAction] = []
            if let position {
                if position >= 1 { expectedActions += [.pin, .moveUp] }
                if position <= visible.count - 2 { expectedActions.append(.moveDown) }
            }
            #expect(original.orderActions(for: agent) == expectedActions, context)

            // MARK: 排序
            for action in OrderAction.allCases {
                var sorted = original
                let changed = sorted.applyOrderAction(action, to: agent)
                #expect(changed == expectedActions.contains(action), context)
                guard changed, let position else {
                    #expect(sorted == original, "不适用的操作不改设置；\(context.rawValue)，操作 \(action.rawValue)")
                    continue
                }
                effectiveSorts += 1
                let detail = Comment(rawValue: "\(context.rawValue)，操作 \(action.rawValue)，结果 [\(names(sorted.agentOrder))]")

                // 只改顺序，且结果仍是四家的排列
                #expect(sorted == withOrder(original, sorted.agentOrder), detail)
                #expect(Set(sorted.agentOrder) == Set(AgentID.allCases) && sorted.agentOrder.count == AgentID.allCases.count, detail)

                // 可见顺序：置顶移到最前，上移、下移与相邻的开启的家对调
                var expectedVisible = visible
                switch action {
                case .pin: expectedVisible.insert(expectedVisible.remove(at: position), at: 0)
                case .moveUp: expectedVisible.swapAt(position - 1, position)
                case .moveDown: expectedVisible.swapAt(position, position + 1)
                }
                #expect(sorted.visibleAgents == expectedVisible, detail)

                let newFirst = try #require(expectedVisible.first)
                if newFirst != visible.first {
                    // 第一位易主：新的第一位在下标 0，其余各家（含关闭的家）相对先后不变
                    #expect(sorted.agentOrder.first == newFirst, detail)
                    #expect(sorted.agentOrder.filter { $0 != newFirst } == order.filter { $0 != newFirst }, detail)
                    #expect(Menubar.effectiveAgent(settings: sorted) == newFirst, detail)
                } else {
                    // 第一位不变：恰有两个下标的值改变，关闭的家下标不变
                    let changedIndices = order.indices.filter { order[$0] != sorted.agentOrder[$0] }
                    #expect(changedIndices.count == 2, detail)
                    #expect(changedIndices.allSatisfy { enabled.contains(order[$0]) }, detail)
                    #expect(Menubar.effectiveAgent(settings: sorted) == menubarAgent, detail)
                    // 紧接着对同一家做反向操作恢复原设置（置顶总使第一位易主，不会走到这里）
                    let reverse: OrderAction = action == .moveUp ? .moveDown : .moveUp
                    var restored = sorted
                    let reversed = restored.applyOrderAction(reverse, to: agent)
                    #expect(reversed, detail)
                    #expect(restored == original, detail)
                }
                // 上移与下移互为反向：无论第一位是否易主，可见顺序都能还原
                if action != .pin {
                    var roundTrip = sorted
                    let movedBack = roundTrip.applyOrderAction(action == .moveUp ? .moveDown : .moveUp, to: agent)
                    #expect(movedBack, detail)
                    #expect(roundTrip.visibleAgents == visible, detail)
                }
            }

            // MARK: 开关
            let wasEnabled = enabled.contains(agent)
            var unchanged = original
            let repeatedToggle = unchanged.setEnabled(wasEnabled, for: agent)
            #expect(!repeatedToggle, context)
            #expect(unchanged == original, context)

            var toggled = original
            let didToggle = toggled.setEnabled(!wasEnabled, for: agent)
            #expect(didToggle, context)
            let detail = Comment(rawValue: "\(context.rawValue)，\(wasEnabled ? "关闭" : "开启")后 [\(names(toggled.agentOrder))]")
            var expectedEnabled = enabled
            if wasEnabled { expectedEnabled.remove(agent) } else { expectedEnabled.insert(agent) }
            // 只可能改顺序与启用集合
            var expectedRest = withOrder(original, toggled.agentOrder)
            expectedRest.enabledAgents = expectedEnabled
            #expect(toggled == expectedRest, detail)

            if wasEnabled {
                disables += 1
                // 关闭：顺序不变，可见顺序去掉该家；只有关闭菜单栏那家才改变菜单栏
                #expect(toggled.agentOrder == order, detail)
                #expect(toggled.visibleAgents == visible.filter { $0 != agent }, detail)
                let expectedMenubar = agent == menubarAgent ? visible.dropFirst().first : menubarAgent
                #expect(Menubar.effectiveAgent(settings: toggled) == expectedMenubar, detail)

                // 关闭再开启恢复原设置；例外：关闭的是菜单栏那家且还有其他开启的家，它排到新的菜单栏那家之后
                var reopened = toggled
                let didReopen = reopened.setEnabled(true, for: agent)
                #expect(didReopen, detail)
                if agent == menubarAgent, visible.count > 1 {
                    #expect(reopened.visibleAgents == [visible[1], agent] + visible.dropFirst(2), detail)
                    #expect(reopened.enabledAgents == enabled, detail)
                } else {
                    #expect(reopened == original, detail)
                }
            } else {
                enables += 1
                if let menubarAgent {
                    // 开启：菜单栏那家不变；该家原在它之前时只把它移到最前，否则顺序不变
                    #expect(Menubar.effectiveAgent(settings: toggled) == menubarAgent, detail)
                    let agentIndex = try #require(order.firstIndex(of: agent))
                    let menubarIndex = try #require(order.firstIndex(of: menubarAgent))
                    let expectedOrder = agentIndex < menubarIndex ? [menubarAgent] + order.filter { $0 != menubarAgent } : order
                    #expect(toggled.agentOrder == expectedOrder, detail)
                    // 新开启的家按原有相对先后出现在菜单栏那家之后
                    #expect(toggled.visibleAgents == [menubarAgent] + order.filter { $0 != menubarAgent && expectedEnabled.contains($0) }, detail)
                } else {
                    // 此前一家都未开启：顺序不变，该家上菜单栏
                    #expect(toggled.agentOrder == order, detail)
                    #expect(Menubar.effectiveAgent(settings: toggled) == agent, detail)
                }
                // 开启再关闭：可见顺序与菜单栏恢复，顺序保持开启时移动后的先后
                var closedAgain = toggled
                let didCloseAgain = closedAgain.setEnabled(false, for: agent)
                #expect(didCloseAgain, detail)
                #expect(closedAgain.visibleAgents == visible, detail)
                #expect(Menubar.effectiveAgent(settings: closedAgain) == menubarAgent, detail)
                #expect(closedAgain.agentOrder == toggled.agentOrder, detail)
            }
        }
    }

    // 防止循环被意外缩小：每种顺序下有效排序 51 次、开启 32 次、关闭 32 次（24 种顺序合计 1224、768、768）
    #expect(effectiveSorts == 51)
    #expect(enables == 32)
    #expect(disables == 32)
}

@Test(arguments: [
    ([AgentID](), [AgentID.claude, .codex, .deepseek, .antigravity]),
    ([.deepseek], [.deepseek, .claude, .codex, .antigravity]),
    ([.antigravity, .antigravity, .antigravity], [.antigravity, .claude, .codex, .deepseek]),
    ([.codex, .antigravity, .codex, .claude, .antigravity], [.codex, .antigravity, .claude, .deepseek]),
    ([.antigravity, .deepseek, .codex, .claude], [.antigravity, .deepseek, .codex, .claude]),
    // 超过四项：重复项全部丢弃，只保留各自第一次出现的位置
    ([.deepseek, .claude, .deepseek, .codex, .claude, .antigravity, .codex, .deepseek], [.deepseek, .claude, .codex, .antigravity]),
])
func normalizedOrderDropsDuplicatesAndAppendsMissing(_ input: [AgentID], _ expected: [AgentID]) {
    #expect(AppSettings.normalizedOrder(input) == expected)
    // 归一是幂等的
    #expect(AppSettings.normalizedOrder(expected) == expected)
    // 经属性赋值与直接调用结果相同，且不影响其余字段
    var settings = AppSettings()
    settings.enabledAgents = [.codex]
    settings.agentOrder = input
    #expect(settings.agentOrder == expected)
    #expect(settings.enabledAgents == [.codex])
}

@Test func agentOrderParticipatesInEquality() {
    var reordered = AppSettings()
    reordered.agentOrder = [.codex]
    #expect(reordered != AppSettings())
    reordered.agentOrder = AgentID.allCases
    #expect(reordered == AppSettings())
}

@Test func encodingWritesExactlyFiveKeysWithDerivedMenubarAgent() throws {
    func encoded(_ settings: AppSettings) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
    }
    let keys: Set<String> = ["refreshIntervalSeconds", "menubarAgent", "enabledAgents", "menubarWindows", "agentOrder"]

    // 默认值也写满 5 个键；一家都未开启时 menubarAgent 为顺序中的第一家
    let defaults = try encoded(AppSettings())
    #expect(Set(defaults.keys) == keys)
    #expect(defaults["menubarAgent"] as? String == "claude")
    #expect(defaults["agentOrder"] as? [String] == ["claude", "codex", "deepseek", "antigravity"])
    #expect((defaults["enabledAgents"] as? [String])?.isEmpty == true)

    // 顺序中靠前的家关闭：menubarAgent 写第一个开启的家，而不是 agentOrder[0]
    var custom = AppSettings()
    custom.agentOrder = [.antigravity, .deepseek, .codex, .claude]
    custom.enabledAgents = [.claude, .codex]
    let object = try encoded(custom)
    #expect(Set(object.keys) == keys)
    #expect(object["menubarAgent"] as? String == "codex")
    #expect(object["agentOrder"] as? [String] == ["antigravity", "deepseek", "codex", "claude"])
    #expect(Set(object["enabledAgents"] as? [String] ?? []) == ["claude", "codex"])

    // 全部关闭后 menubarAgent 回到顺序中的第一家
    custom.enabledAgents = []
    #expect(try encoded(custom)["menubarAgent"] as? String == "antigravity")
}

@Test func decodingPrefersUsableAgentOrderOverMenubarAgentKey() throws {
    func order(_ json: String) throws -> [AgentID] {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)).agentOrder
    }
    // 顺序里只要剩一项可用，就不看 menubarAgent 键
    #expect(try order(#"{"agentOrder":[7,"kimi","deepseek"],"menubarAgent":"antigravity"}"#) == [.deepseek, .claude, .codex, .antigravity])
    // 顺序为对象（不是数组）时按缺失处理，由 menubarAgent 键推出
    #expect(try order(#"{"agentOrder":{"0":"codex"},"menubarAgent":"antigravity"}"#) == [.antigravity, .claude, .codex, .deepseek])
    // 两个键都不可用：默认先后，其余字段照常解码
    let fallback = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"agentOrder":[[]],"menubarAgent":null,"enabledAgents":["codex"]}"#.utf8))
    #expect(fallback.agentOrder == AgentID.allCases)
    #expect(fallback.enabledAgents == [.codex])
}
