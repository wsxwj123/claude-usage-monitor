// 排序、置顶与开关时的位置（INTERFACE 3.17）：面板标题悬停按钮与设置页启用开关对顺序的改写规则。
import Foundation

public enum OrderAction: String, CaseIterable, Sendable {
    case pin, moveUp, moveDown          // allCases 顺序即标题行三个按钮槽位从左到右的顺序

    public var title: String {
        switch self {
        case .pin: return "置顶"
        case .moveUp: return "上移"
        case .moveDown: return "下移"
        }
    }
}

extension AppSettings {
    /// 顺序归一：去掉重复项（保留第一次出现），缺少的家按 AgentID.allCases 的先后补在末尾。
    static func normalizedOrder(_ order: [AgentID]) -> [AgentID] {
        var result: [AgentID] = []
        for agent in order + AgentID.allCases where !result.contains(agent) {
            result.append(agent)
        }
        return result
    }

    /// agentOrder 中已开启的家，保持 agentOrder 的先后（3.10）。
    public var visibleAgents: [AgentID] { agentOrder.filter(enabledAgents.contains) }

    /// 某家标题行上适用的按钮：首末位按开启的家计算，关闭的家与只开启一家时没有按钮。
    public func orderActions(for agent: AgentID) -> [OrderAction] {
        let visible = visibleAgents
        guard let index = visible.firstIndex(of: agent) else { return [] }
        return OrderAction.allCases.filter { action in
            switch action {
            case .pin, .moveUp: return index >= 1
            case .moveDown: return index <= visible.count - 2
            }
        }
    }

    /// 只改写 agentOrder；action 不适用于该家时返回 false 且设置不变。
    @discardableResult public mutating func applyOrderAction(_ action: OrderAction, to agent: AgentID) -> Bool {
        let visible = visibleAgents
        guard orderActions(for: agent).contains(action), let index = visible.firstIndex(of: agent) else { return false }
        // 第一位易主（上移到第一位、第一位下移）一律按对新的第一位置顶处理：
        // 只互换下标的话，新的第一位仍排在原先在它前面的关闭的家之后
        switch action {
        case .pin:
            moveToFront(agent)
        case .moveUp:
            if index == 1 { moveToFront(agent) } else { swapInOrder(agent, visible[index - 1]) }
        case .moveDown:
            if index == 0 { moveToFront(visible[1]) } else { swapInOrder(agent, visible[index + 1]) }
        }
        return true
    }

    /// 设置页启用开关的唯一入口；enabled 与当前状态相同时返回 false 且设置不变。
    @discardableResult public mutating func setEnabled(_ enabled: Bool, for agent: AgentID) -> Bool {
        guard enabled != enabledAgents.contains(agent) else { return false }
        guard enabled else {
            // 关闭的家在顺序中保留原位置
            enabledAgents.remove(agent)
            return true
        }
        // 菜单栏那家取开启前的值，位置按 agentOrder 中的下标比较：新开启的家排在它之前时，
        // 只把菜单栏那家移到最前，菜单栏显示的家因此不变，其余各家相对先后不变
        if let menubarAgent = visibleAgents.first,
           let menubarIndex = agentOrder.firstIndex(of: menubarAgent),
           let agentIndex = agentOrder.firstIndex(of: agent),
           agentIndex < menubarIndex {
            moveToFront(menubarAgent)
        }
        enabledAgents.insert(agent)
        return true
    }

    /// 把该家移到下标 0，其余各家（含关闭的家）保持相对先后。
    private mutating func moveToFront(_ agent: AgentID) {
        agentOrder = [agent] + agentOrder.filter { $0 != agent }
    }

    /// 两家在 agentOrder 中互换下标，其余各家下标不变。
    private mutating func swapInOrder(_ first: AgentID, _ second: AgentID) {
        var order = agentOrder
        guard let firstIndex = order.firstIndex(of: first), let secondIndex = order.firstIndex(of: second) else { return }
        order.swapAt(firstIndex, secondIndex)
        agentOrder = order
    }
}
